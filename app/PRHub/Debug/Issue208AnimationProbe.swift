#if DEBUG && os(iOS)
    import SwiftUI
    import UIKit
    import notify
    import PRKit

    /// Observe without animating or refreshing the view. XCTest can only read the history
    /// after it returns from waiting for the app to idle.
    struct Issue208AnimationProbe: UIViewRepresentable {
        func makeUIView(context _: Context) -> Sampler {
            Sampler()
        }

        func updateUIView(_: Sampler, context _: Context) {}

        final class Sampler: UIView {
            private var history: [String] = []
            private var sampling: Task<Void, Never>?
            private var token: Int32 = 0
            private var sleeps = 0
            private var observer: CFRunLoopObserver?

            override var accessibilityValue: String? {
                get { history.joined(separator: "\n") + (history.count == 15 ? "\nComplete" : "") }
                set {}
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                sampling?.cancel()
                if token != 0 { notify_cancel(token); token = 0 }
                if let observer { CFRunLoopObserverInvalidate(observer) }
                guard window != nil else { return }
                isAccessibilityElement = true
                accessibilityIdentifier = "issue-208-animations"
                accessibilityLabel = "Animation history"
                isUserInteractionEnabled = false
                observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) {
                    [weak self] _, _ in MainActor.assumeIsolated { self?.sleeps += 1 }
                }
                if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
                notify_register_dispatch("net.prhub.fixture.issue208.press", &token, .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.start() }
                }
            }

            private func start() {
                sampling?.cancel()
                history.removeAll()
                sampling = Task { [weak self] in
                    let clock = ContinuousClock()
                    let start = clock.now
                    for index in 0 ... 14 {
                        if index > 0 {
                            try? await clock.sleep(until: start.advanced(by: .seconds(5 * index)))
                        }
                        guard !Task.isCancelled else { return }
                        self?.sample()
                    }
                }
            }

            private func sample() {
                guard let scene = window?.windowScene, let key = scene.windows.first(where: \.isKeyWindow) else { return }
                var lines: [String] = []
                func visit(_ layer: CALayer, owner: String) {
                    let view = (layer.delegate as? UIView).map { String(describing: type(of: $0)) } ?? owner
                    if let keys = layer.animationKeys(), !keys.isEmpty {
                        let animations = keys.sorted().map { key in
                            guard let animation = layer.animation(forKey: key) else { return key }
                            return "\(key) begin=\(animation.beginTime) duration=\(animation.duration) repeat=\(animation.repeatCount) removed=\(animation.isRemovedOnCompletion)"
                        }
                        lines.append("\(view) \(type(of: layer)) \(ObjectIdentifier(layer)) \(layer.frame) \(animations.joined(separator: ", "))")
                    }
                    for sublayer in layer.sublayers ?? [] {
                        visit(sublayer, owner: view)
                    }
                }
                visit(key.layer, owner: "UIWindow")
                let time = ProcessInfo.processInfo.systemUptime
                let next = CFRunLoopGetNextTimerFireDate(CFRunLoopGetMain(), .defaultMode)
                let links = Issue208DisplayLinks.active.sorted().joined(separator: ", ")
                history.append("\(time) \(lines.count) animated layers, main beforeWaiting=\(sleeps), next timer=\(next), app display links=[\(links)]\n" + lines.joined(separator: "\n"))
                sleeps = 0
            }
        }
    }
#endif
