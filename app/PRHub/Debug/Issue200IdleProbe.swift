#if DEBUG && os(iOS)
    import SwiftUI
    import UIKit

    /// Trace only (jai/prhub#200, #208): what keeps the app from idling after a hardware key. It observes without
    /// animating or refreshing any view. XCTest reads the history through this view's accessibility value, which
    /// does not wait for the app to idle.
    struct Issue200IdleProbe: UIViewRepresentable {
        func makeUIView(context _: Context) -> Sampler {
            Sampler()
        }

        func updateUIView(_: Sampler, context _: Context) {}

        final class Sampler: UIView {
            private var history: [String] = []
            private var sampling: Task<Void, Never>?
            private var observers: [NSObjectProtocol] = []
            private var lastShape: [String] = []

            override var accessibilityValue: String? {
                get { history.joined(separator: "\n") }
                set {}
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                sampling?.cancel()
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = []
                guard window != nil else { return }
                isAccessibilityElement = true
                accessibilityIdentifier = "issue-200-idle"
                accessibilityLabel = "Idle trace"
                isUserInteractionEnabled = false
                let names: [(Notification.Name, String)] = [
                    (UIResponder.keyboardWillShowNotification, "willShow"),
                    (UIResponder.keyboardDidShowNotification, "didShow"),
                    (UIResponder.keyboardWillHideNotification, "willHide"),
                    (UIResponder.keyboardDidHideNotification, "didHide"),
                    (UIResponder.keyboardWillChangeFrameNotification, "willChangeFrame"),
                ]
                for (name, label) in names {
                    observers.append(NotificationCenter.default.addObserver(
                        forName: name, object: nil, queue: .main
                    ) { [weak self] note in
                        let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                        let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
                        MainActor.assumeIsolated {
                            self?.record("keyboard \(label) end=\(end.map { "\($0)" } ?? "-") duration=\(duration ?? -1)")
                        }
                    })
                }
                observers.append(NotificationCenter.default.addObserver(
                    forName: Notification.Name("PRHubIssue200Trace"), object: nil, queue: .main
                ) { [weak self] note in
                    let event = note.object as? String ?? "-"
                    MainActor.assumeIsolated { self?.record("app " + event) }
                })
                sampling = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.sample()
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }

            private func record(_ line: String) {
                history.append(String(format: "%.2f ", ProcessInfo.processInfo.systemUptime) + line)
                if history.count > 400 { history.removeFirst(history.count - 400) }
            }

            private func sample() {
                guard let scene = window?.windowScene else { return }
                var lines: [String] = []
                func visit(_ layer: CALayer, owner: String) {
                    let view = (layer.delegate as? UIView).map { String(describing: type(of: $0)) } ?? owner
                    if let keys = layer.animationKeys(), !keys.isEmpty {
                        let animations = keys.sorted().map { key in
                            guard let animation = layer.animation(forKey: key) else { return key }
                            let path = (animation as? CAPropertyAnimation)?.keyPath ?? "-"
                            return "\(key)[\(path)] begin=\(animation.beginTime) duration=\(animation.duration) repeat=\(animation.repeatCount)"
                        }
                        lines.append("  \(view) \(type(of: layer)) \(layer.frame) \(animations.joined(separator: ", "))")
                    }
                    for sublayer in layer.sublayers ?? [] {
                        visit(sublayer, owner: view)
                    }
                }
                for window in scene.windows {
                    visit(window.layer, owner: String(describing: type(of: window)))
                }
                let shape = lines.map { $0.replacingOccurrences(of: #"begin=[0-9.]+"#, with: "", options: .regularExpression) }
                guard shape != lastShape else { return }
                lastShape = shape
                record("\(lines.count) animated layers, now \(CACurrentMediaTime())"
                    + (lines.isEmpty ? "" : "\n" + lines.joined(separator: "\n")))
            }
        }
    }
#endif
