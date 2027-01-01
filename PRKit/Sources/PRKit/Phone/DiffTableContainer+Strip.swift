#if os(iOS)
    import SwiftUI
    import UIKit

    /// The key lines strip on a phone or an iPad (DESIGN.md, The key lines strip): pinned with the file header, right
    /// above it, so it takes its place from the same layout (`DiffPinnedLayout`) in the same pass, and never slides over
    /// the header when the bars come and go (jai/prhub#212). It stays on the visible width while the code scrolls sideways.
    extension DiffTableContainer {
        /// Shows `content` as the strip, or takes the strip away.
        func update(strip content: AnyView?) {
            guard let content else {
                guard let strip else {
                    return
                }
                strip.view.removeFromSuperview()
                stripReach.removeFromSuperview()
                self.strip = nil
                stripHeight = 0
                applyTopInset()
                return
            }
            if let strip {
                strip.rootView = content
            } else {
                let host = UIHostingController(rootView: content)
                // Placed below the safe area already: the host adds none of its own.
                host.safeAreaRegions = []
                host.view.backgroundColor = .clear
                stripReach.backgroundColor = DiffStyle.stripBackground
                stripReach.isUserInteractionEnabled = false
                addSubview(stripReach)
                addSubview(host.view)
                strip = host
            }
            setNeedsLayout()
        }

        /// The strip's height at the diff's width. A new height moves the top inset, and the header with it.
        func measureStrip() {
            guard let strip, bounds.width > 0 else {
                return
            }
            let height = strip.sizeThatFits(in: CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
            guard abs(height - stripHeight) > 0.5 else {
                return
            }
            stripHeight = height.rounded(.up)
            applyTopInset()
        }

        /// The strip at the layout's strip top, over the table, and its fill up behind the clock with the bars gone.
        func placeStrip() {
            guard let strip else {
                return
            }
            let layout = pinnedLayout
            UIView.performWithoutAnimation {
                strip.view.frame = CGRect(x: contentOffset.x, y: layout.stripTop, width: bounds.width, height: layout.stripHeight)
                stripReach.isHidden = layout.stripReach <= 0
                stripReach.frame = CGRect(x: contentOffset.x, y: 0, width: bounds.width, height: layout.stripReach)
            }
        }
    }
#endif
