#if DEBUG && os(iOS)
    import SwiftUI
    import UIKit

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

            override var accessibilityValue: String? {
                get { history.joined(separator: "\n") }
                set {}
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                sampling?.cancel()
                guard window != nil else { return }
                isAccessibilityElement = true
                accessibilityIdentifier = "issue-208-animations"
                accessibilityLabel = "Animation history"
                isUserInteractionEnabled = false
                sampling = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.sample()
                        try? await Task.sleep(for: .seconds(2))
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
                history.append("\(time) \(lines.count) animated layers\n" + lines.joined(separator: "\n"))
                if history.count > 36 { history.removeFirst() }
            }
        }
    }
#endif
