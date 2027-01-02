#if os(iOS)
    import SwiftUI
    import UIKit

    /// The key lines strip on a phone or an iPad (DESIGN.md, The key lines strip): pinned with the file header, right
    /// above it, so it takes its place from the same layout (`DiffPinnedLayout`) in the same pass, and never slides over
    /// the header when the bars come and go (jai/prhub#212). It stays on the visible width while the code scrolls sideways.
    /// The strip's host, its fill up behind the clock, and the room it takes from the diff's top.
    @MainActor
    final class DiffPinnedStrip {
        var host: DiffStripHost?
        let reach = UIView()
        var height: CGFloat = 0
        /// What the height was measured at: a new width, text size or content measures it again, and nothing else does
        /// (layout runs on every frame of a sideways scroll).
        var measured: (width: CGFloat, textSize: UIContentSizeCategory)?
    }

    /// The strip's host. Its pills scroll sideways in a scroll view of SwiftUI's, which asks for the status bar's tap as
    /// any scroll view does, and UIKit scrolls nothing when two ask: the table alone does (jai/prhub#214 review, M3).
    final class DiffStripHost: UIHostingController<AnyView> {
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            Self.leaveStatusBarTap(view)
        }

        private static func leaveStatusBarTap(_ view: UIView) {
            (view as? UIScrollView)?.scrollsToTop = false
            view.subviews.forEach(leaveStatusBarTap)
        }
    }

    extension DiffTableContainer {
        /// Shows `content` as the strip, or takes the strip away.
        func update(strip content: AnyView?) {
            guard let content else {
                guard let strip = pinnedStrip.host else {
                    return
                }
                strip.view.removeFromSuperview()
                pinnedStrip.reach.removeFromSuperview()
                pinnedStrip.host = nil
                pinnedStrip.height = 0
                pinnedStrip.measured = nil
                accessibilityElements = nil
                applyTopInset()
                return
            }
            if let strip = pinnedStrip.host {
                strip.rootView = content
            } else {
                let host = DiffStripHost(rootView: content)
                // Placed below the safe area already: the host adds none of its own.
                host.safeAreaRegions = []
                host.view.backgroundColor = .clear
                pinnedStrip.reach.backgroundColor = DiffStyle.stripBackground
                // A touch behind the clock lands on the fill and does nothing, as on the header's reach: never on a
                // line nobody sees (jai/prhub#212).
                pinnedStrip.reach.isUserInteractionEnabled = true
                addSubview(pinnedStrip.reach)
                addSubview(host.view)
                pinnedStrip.host = host
                // VoiceOver reads the strip before the diff, as it is drawn: above the rows.
                accessibilityElements = [host.view as Any, table]
            }
            pinnedStrip.measured = nil
            setNeedsLayout()
        }

        /// The strip's height at the diff's width, when the width, the text size or the content is new. A new height
        /// moves the top inset, and the header with it.
        func measureStrip() {
            let textSize = traitCollection.preferredContentSizeCategory
            guard let strip = pinnedStrip.host, bounds.width > 0,
                  pinnedStrip.measured.map({ $0.width != bounds.width || $0.textSize != textSize }) ?? true
            else {
                return
            }
            pinnedStrip.measured = (bounds.width, textSize)
            let height = strip.sizeThatFits(in: CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
                .rounded(.up)
            guard height != pinnedStrip.height else {
                return
            }
            pinnedStrip.height = height
            applyTopInset()
        }

        /// The strip at the layout's strip top, over the table, and its fill up behind the clock with the bars gone.
        func placeStrip() {
            guard let strip = pinnedStrip.host else {
                return
            }
            let layout = pinnedLayout
            UIView.performWithoutAnimation {
                strip.view.frame = CGRect(x: contentOffset.x, y: layout.stripTop, width: bounds.width, height: layout.stripHeight)
                pinnedStrip.reach.isHidden = layout.stripReach <= 0
                pinnedStrip.reach.frame = CGRect(x: contentOffset.x, y: 0, width: bounds.width, height: layout.stripReach)
            }
        }
    }
#endif
