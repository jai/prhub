#if os(iOS)
    import SwiftUI
    import UIKit

    /// Pops a `UINavigationController` inside an external-package tab (such as `FeatureRequestsView`) back to its root
    /// when that tab's reset token increments:
    /// - Compact (`UINavigationController` under the tab): pops to the root list.
    /// - Regular (`UISplitViewController` under the tab): pops only the secondary (detail) column's
    ///   `UINavigationController` back to the selected item's root, without blanking the detail pane or collapsing the
    ///   sidebar.
    /// Leaves presented modals (sheets, covers, alerts) untouched.
    struct TabNavigationPopBridge: UIViewControllerRepresentable {
        let resetToken: Int

        func makeUIViewController(context _: Context) -> Probe {
            Probe(initialResetToken: resetToken)
        }

        func updateUIViewController(_ probe: Probe, context _: Context) {
            probe.handle(resetToken: resetToken)
        }

        final class Probe: UIViewController {
            private var lastResetToken: Int

            init(initialResetToken: Int) {
                lastResetToken = initialResetToken
                super.init(nibName: nil, bundle: nil)
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                nil
            }

            func handle(resetToken: Int) {
                guard resetToken != lastResetToken else {
                    return
                }
                lastResetToken = resetToken
                popToRootIfNeeded()
            }

            private func popToRootIfNeeded() {
                guard let tabRoot = owningTabRoot(), tabRoot.presentedViewController == nil else {
                    return
                }
                if let split = firstDescendant(of: tabRoot, as: UISplitViewController.self) {
                    guard split.presentedViewController == nil else {
                        return
                    }
                    let column: UISplitViewController.Column = split.isCollapsed ? .compact : .secondary
                    if let target = split.viewController(for: column),
                       let nav = firstDescendant(of: target, as: UINavigationController.self),
                       nav.viewControllers.count > 1,
                       nav.presentedViewController == nil,
                       nav.topViewController?.presentedViewController == nil
                    {
                        nav.popToRootViewController(animated: true)
                    }
                    return
                }
                if let nav = firstDescendant(of: tabRoot, as: UINavigationController.self),
                   nav.viewControllers.count > 1,
                   nav.presentedViewController == nil,
                   nav.topViewController?.presentedViewController == nil
                {
                    nav.popToRootViewController(animated: true)
                }
            }

            /// Walks up to this tab's direct child under `UITabBarController` so we never cross into sibling tabs.
            private func owningTabRoot() -> UIViewController? {
                var current = parent
                while let next = current?.parent, !(next is UITabBarController) {
                    current = next
                }
                return current
            }

            private func firstDescendant<T: UIViewController>(
                of root: UIViewController, as _: T.Type
            ) -> T? {
                if let match = root as? T {
                    return match
                }
                for child in root.children {
                    if let match = firstDescendant(of: child, as: T.self) {
                        return match
                    }
                }
                return nil
            }
        }
    }
#endif
