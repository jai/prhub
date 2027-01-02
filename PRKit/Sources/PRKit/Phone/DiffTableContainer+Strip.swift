#if os(iOS)
    import SwiftUI
    import UIKit

    /// The key lines strip on a phone or an iPad (DESIGN.md, The key lines strip): pinned with the file header, right
    /// above it, so it takes its place from the same layout (`DiffPinnedLayout`) in the same pass, and never slides over
    /// the header when the bars come and go (jai/prhub#212). It stays on the visible width while the code scrolls sideways.
    /// The strip's host, its fill up behind the clock, and the room it takes from the diff's top.
    @MainActor
    final class DiffPinnedStrip {
        var host: UIHostingController<AnyView>?
        let reach = UIView()
        var height: CGFloat = 0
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
                applyTopInset()
                return
            }
            if let strip = pinnedStrip.host {
                strip.rootView = content
            } else {
                let host = UIHostingController(rootView: content)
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
            }
            setNeedsLayout()
        }

        /// The strip's height at the diff's width. A new height moves the top inset, and the header with it.
        func measureStrip() {
            guard let strip = pinnedStrip.host, bounds.width > 0 else {
                return
            }
            let height = strip.sizeThatFits(in: CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
            guard abs(height - pinnedStrip.height) > 0.5 else {
                return
            }
            pinnedStrip.height = height.rounded(.up)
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
