import PRKitCore
import PRKitDesign
import SwiftUI

/// The phone's own navigation-bar and list API where the Mac has none, so a shared screen says what it wants once:
/// on the phone each is exactly the iOS call it names, on the Mac the nearest thing a window has, or nothing.
public extension View {
    /// The phone's inline title; a Mac window has no navigation bar to size.
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
            navigationBarTitleDisplayMode(.inline)
        #else
            self
        #endif
    }

    /// A page that scrolls under its title: the bar is the page's own ground, solid, so the page ends at the bar's foot
    /// and none of its words can be read behind the title. At rest it is the page's colour and cannot be seen. iOS 26's
    /// soft edge only blurs the words, and its hard edge only fades them: both left them readable under an iPad's
    /// title, which sits below the tabs (Jai's picture, 2026-11-26). The diff's bars are solid too. A Mac window's
    /// toolbar already is.
    func titleClearOfThePage() -> some View {
        #if os(iOS)
            toolbarBackground(Color.groundPage, for: .navigationBar)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        #else
            self
        #endif
    }

    /// The phone's compact gaps between list sections; the Mac's lists keep their own.
    func compactListSections() -> some View {
        #if os(iOS)
            listSectionSpacing(.compact)
        #else
            self
        #endif
    }

    /// On a wide iPad, keeps every scroll view under it to the width of an iPad in portrait, centred. The phone, the Mac
    /// and narrower iPad windows keep their own margins; a diff's table is UIKit, so it keeps the whole width.
    func readableContentWidth() -> some View {
        #if os(iOS)
            modifier(ReadableContentWidth())
        #else
            self
        #endif
    }

    /// A bar over the content, held to the same width as the content under it on a wide iPad.
    func readableBarWidth() -> some View {
        #if os(iOS)
            frame(maxWidth: ReadableContentWidth.widest).frame(maxWidth: .infinity)
        #else
            self
        #endif
    }

    /// A sheet's or popover's own scroll margins, not the readable-width screen's it inherits (UI bug 015: a strip).
    func presentedScrollMargins() -> some View {
        contentMargins(.horizontal, 0, for: .scrollContent)
    }

    /// A sheet's content: a sheet sets its own width, so on an iPad it swaps the margins of the screen under it for a
    /// form's own. No margin at all would take the corners off its sections.
    func sheetContentWidth() -> some View {
        #if os(iOS)
            modifier(SheetContentWidth())
        #else
            self
        #endif
    }

    /// The phone's full-screen cover; a sheet over the Mac's window.
    func fullScreenCoverOrSheet<Content: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
            fullScreenCover(isPresented: isPresented, content: content)
        #else
            sheet(isPresented: isPresented, content: content)
        #endif
    }

    /// A sheet's content: the phone's as it is; on the Mac, a Form grouped as the phone draws it, at a size a sheet
    /// can hold — a Mac sheet otherwise shrinks to its content's least.
    func macSheetSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
            formStyle(.grouped)
                .frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #else
            self
        #endif
    }

    /// Pull to refresh on the phone; a Mac has no pull, so there the toolbar's Refresh and ⌘R run the same action.
    func refreshableWithCommand(action: @escaping @Sendable () async -> Void) -> some View {
        #if os(macOS)
            refreshable(action: action)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            Task { await action() }
                        }
                        .keyboardShortcut("r")
                    }
                }
        #else
            refreshable(action: action)
        #endif
    }

    /// A screen pushed onto a navigation stack: on the Mac it slides a short way in from the right and fades up as it
    /// appears. A stack inside the Mac's sidebar swaps its screens in one frame — macOS animates a stack only outside a
    /// split view, with or without an animation around the push — so the motion is the screen's own. The phone's stack
    /// slides its screens itself.
    func pushedOnMac() -> some View {
        #if os(macOS)
            modifier(MacPushedScreen())
        #else
            self
        #endif
    }

    /// A stack's first screen: on the Mac it slides back in from the left and fades up when Back returns to it
    /// (`atRoot` turning true), the other half of `pushedOnMac`. The phone's stack slides it back itself.
    func returnedToOnMac(atRoot: Bool) -> some View {
        #if os(macOS)
            modifier(MacReturnedScreen(atRoot: atRoot))
        #else
            self
        #endif
    }

    /// The phone's zoom out of `sourceID` as a cover opens; a Mac sheet comes down as sheets do.
    func zoomTransition(sourceID: some Hashable, in namespace: Namespace.ID) -> some View {
        #if os(iOS)
            navigationTransition(.zoom(sourceID: sourceID, in: namespace))
        #else
            self
        #endif
    }
}

public extension ToolbarItemPlacement {
    /// The phone's top bar, trailing; the Mac's primary-action place in the toolbar.
    static var barTrailing: ToolbarItemPlacement {
        #if os(iOS)
            .topBarTrailing
        #else
            .primaryAction
        #endif
    }

    /// The phone's top bar, leading; the Mac's navigation place in the toolbar.
    static var barLeading: ToolbarItemPlacement {
        #if os(iOS)
            .topBarLeading
        #else
            .navigation
        #endif
    }
}

public extension SearchFieldPlacement {
    /// The phone's drawer under the navigation bar; the Mac's search field in the toolbar.
    static var drawer: SearchFieldPlacement {
        #if os(iOS)
            .navigationBarDrawer(displayMode: .automatic)
        #else
            .toolbar
        #endif
    }
}

#if os(iOS)
    private struct SheetContentWidth: ViewModifier {
        @Environment(\.horizontalSizeClass) private var sizeClass

        func body(content: Content) -> some View {
            if sizeClass == .regular {
                content.contentMargins(.horizontal, 20, for: .scrollContent)
            } else {
                content
            }
        }
    }

    private struct ReadableContentWidth: ViewModifier {
        static let widest: CGFloat = 820
        @Environment(\.horizontalSizeClass) private var sizeClass
        @State private var margin: CGFloat = 0

        func body(content: Content) -> some View {
            if sizeClass == .regular {
                content
                    .contentMargins(.horizontal, margin > 0 ? margin : nil, for: .scrollContent)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        margin = max(0, (width - Self.widest) / 2)
                    }
            } else {
                content
            }
        }
    }
#endif

#if os(macOS)
    /// How far a Mac screen moves as it is pushed or returned to.
    private enum MacScreenMotion {
        static let distance: CGFloat = 60
    }

    private struct MacPushedScreen: ViewModifier {
        @State private var shown = false

        func body(content: Content) -> some View {
            content
                .offset(x: shown ? 0 : MacScreenMotion.distance)
                .opacity(shown ? 1 : 0)
                .onAppear {
                    withAnimation(AppMotion.screen) {
                        shown = true
                    }
                }
        }
    }

    private struct MacReturnedScreen: ViewModifier {
        let atRoot: Bool
        @State private var offset: CGFloat = 0
        @State private var opacity = 1.0

        func body(content: Content) -> some View {
            content
                .offset(x: offset)
                .opacity(opacity)
                .onChange(of: atRoot) { _, atRoot in
                    guard atRoot else {
                        return
                    }
                    offset = -MacScreenMotion.distance
                    opacity = 0
                    // On the run loop's next turn: set in the same update, SwiftUI would draw only where it ends.
                    Task { @MainActor in
                        withAnimation(AppMotion.screen) {
                            offset = 0
                            opacity = 1
                        }
                    }
                }
        }
    }
#endif

/// Opens a value on the `NavigationStack` around it, for `StackLink`.
public struct StackPush {
    public let path: Binding<NavigationPath>

    public init(path: Binding<NavigationPath>) {
        self.path = path
    }

    @MainActor public func callAsFunction(_ value: some Hashable) {
        path.wrappedValue.append(value)
    }
}

public extension EnvironmentValues {
    @Entry var stackPush: StackPush?
}

public extension View {
    /// On a `NavigationStack` with `StackLink`s in it.
    func stackLinks(in path: Binding<NavigationPath>) -> some View {
        environment(\.stackPush, StackPush(path: path))
    }
}

/// A list row that opens a screen. The phone's is a `NavigationLink`. The Mac's reads the click itself: there a link in a
/// list opens through the list's selection, which keeps the row selected after Back, so it won't open twice, and in a tab
/// reached from the sidebar can select the row and open nothing. A button inside the row still takes its own clicks.
public struct StackLink<Value: Hashable, Label: View>: View {
    public let value: Value
    @ViewBuilder public let label: Label
    @Environment(\.stackPush) private var push

    public init(value: Value, @ViewBuilder label: () -> Label) {
        self.value = value
        self.label = label()
    }

    public var body: some View {
        #if os(iOS)
            NavigationLink(value: value) { label }
        #else
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { push?(value) }
                .accessibilityAddTraits(.isButton)
        #endif
    }
}

/// A tab's `NavigationStack`, whose open screens outlast a trip to another tab. The Mac's sidebar takes a tab's view away
/// while it is not showing: on the way out the stack can clear its path, and coming back it can show its root with a path
/// still set. So on the Mac a tab remembers what it had open as it goes, and opens that again as it comes back, or what a
/// link opened since (`LeftOpenPath`). The path is a `NavigationPath`, or an array of one type of screen.
public struct TabStack<Path: Equatable, Root: View>: View {
    @Binding public var path: Path
    @ViewBuilder public let root: Root
    private let empty: Path
    private let stack: (Binding<Path>, Root) -> NavigationStack<Path, Root>

    #if os(macOS)
        @State private var leftOpen = LeftOpenPath<Path>()
    #endif

    public var body: some View {
        #if os(iOS)
            stack($path, root)
        #else
            stack($path, root)
                .onDisappear { leftOpen.leave(path) }
                .onAppear {
                    guard let open = leftOpen.comeBack(to: path, empty: empty) else {
                        return
                    }
                    path = empty
                    // On the next turn of the run loop, when the new stack is up, and without the push animation: the
                    // screens are simply there, as if they had never gone.
                    Task { @MainActor in
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            path = LeftOpenPath.reopened(open, over: path, empty: empty)
                        }
                    }
                }
        #endif
    }
}

public extension TabStack where Path == NavigationPath {
    init(path: Binding<NavigationPath>, @ViewBuilder root: () -> Root) {
        _path = path
        self.root = root()
        empty = NavigationPath()
        stack = { path, root in NavigationStack(path: path) { root } }
    }
}

public extension TabStack {
    init<Screen: Hashable>(path: Binding<[Screen]>, @ViewBuilder root: () -> Root) where Path == [Screen] {
        _path = path
        self.root = root()
        empty = []
        stack = { path, root in NavigationStack(path: path) { root } }
    }
}
