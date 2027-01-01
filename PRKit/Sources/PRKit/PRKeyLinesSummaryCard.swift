import PRKitDesign
import SwiftUI

public extension PRKeyLines {
    /// The PR at a glance, made with the key lines: its risk, the bugs found and what it does.
    struct Summary: Decodable, Sendable {
        public struct Bug: Decodable, Identifiable, Sendable {
            public let path: String
            public let line: Int
            public let side: String
            public let why: String

            public var id: String {
                "\(path):\(side):\(line)"
            }

            /// The bug as a key line, so a tap shows it in the diff as one does.
            var asItem: Item {
                Item(path: path, line: line, side: side, kind: "risk", why: why)
            }
        }

        /// Whether the PR does what its Linear ticket asks (docs/api.md, "Requirements").
        public struct Requirements: Decodable, Sendable {
            /// `fits`, `mismatch` or `multiple`. A state this build does not know is not shown.
            public let state: String
            /// The ticket checked, or the tickets named when there are several.
            public let tickets: [String]
            /// A mismatch: what the PR misses, one short bullet each.
            public let gaps: [String]

            /// The heading's words, or nil for a state this build does not know.
            var title: String? {
                switch state {
                case "fits": "Requirements fit"
                case "mismatch": "Requirements mismatch"
                case "multiple": "Multiple ticket support not yet implemented"
                default: nil
                }
            }
        }

        /// Whether the PR's title and description read as unedited AI writing (docs/api.md, "AI slop").
        public struct Slop: Decodable, Sendable {
            public let isSlop: Bool
            /// What gave it away, one short bullet each; empty when it isn't slop.
            public let tells: [String]
        }

        /// Does this PR do what it set out to, with evidence from the diff.
        public struct Proof: Decodable, Sendable {
            public let holds: Bool
            public let evidence: String?
        }

        /// Are the tests real: do they exercise the change, mirror the code, or are they missing.
        public struct TestQuality: Decodable, Sendable {
            /// `real`, `mirror`, `missing`, or `not_applicable`.
            public let quality: String
            public let evidence: String?

            var title: String? {
                switch quality {
                case "real": "Tests exercise the change"
                case "mirror": "Tests mirror the implementation"
                case "missing": "Tests missing"
                case "not_applicable": "Tests not applicable"
                default: nil
                }
            }
        }

        /// `low`, `medium` or `high`.
        public let risk: String
        public let riskWhy: String
        /// 3 to 5 short bullets: what the PR does.
        public let points: [String]
        public let bugs: [Bug]
        /// None when the PR names no Linear ticket, or the answer was made before tickets were checked.
        public let requirements: Requirements?
        /// None on an answer made before the check existed.
        public let slop: Slop?
        /// None on an answer made before the proof check existed.
        public let proof: Proof?
        /// None on an answer made before the test quality check existed.
        public let tests: TestQuality?

        /// The description reads as AI slop: the page's red AI trash chip.
        public var isSlop: Bool {
            slop?.isSlop == true
        }

        /// "High risk": the heading's words. A level this build does not know is said as it came.
        var riskTitle: String {
            "\(risk.prefix(1).uppercased())\(risk.dropFirst()) risk"
        }

        /// "No bugs found", "1 bug found", "3 bugs found".
        var bugsTitle: String {
            switch bugs.count {
            case 0: "No bugs found"
            case 1: "1 bug found"
            default: "\(bugs.count) bugs found"
            }
        }
    }
}

/// The PR at a glance. On the PR page the same card also shows the state of its scope check, summary and key lines.
struct PRKeyLinesSummaryCard: View {
    let summary: PRKeyLines.Summary?
    var onPage = false
    var pageReview: PRReviewCardDetails?
    var showKeyLines: (() -> Void)?
    var generate: (() -> Void)?
    /// A bug was tapped: show its line in the diff.
    let showBug: (PRKeyLines.Item) -> Void

    var body: some View {
        parts
            .padding(PRStyle.inset)
            .prCard()
            .textSelection(.enabled)
            // Its own element, holding the others: without this the name goes to every child, a bug's button too.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(onPage ? "pr-summary" : "key-lines-summary")
    }

    private var parts: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            if let pageReview, [pageReview.scope, pageReview.summary, pageReview.keyLines].contains(.generating) {
                PRReviewGeneratingLabel()
            }
            if let pageReview, let notice = pageReview.notice {
                reviewNotice(notice, url: pageReview.aiSettingsURL)
                    .font(.appFootnote)
            }
            if let action = pageReview?.generationAction, let generate {
                Button(action == .retry ? "Try again" : "Generate", action: generate)
                    .buttonStyle(PRButtonStyle(.primary))
                    .accessibilityIdentifier(action == .retry ? "pr-review-retry" : "pr-review-generate")
            }
            if let summary {
                riskAndBugs(summary)
            }
            if let requirements = summary?.requirements, let title = requirements.title {
                part(
                    title, icon: requirementsIcon(requirements.state), tone: requirementsTone(requirements.state),
                    id: "key-lines-summary-requirements"
                ) {
                    ForEach(Array(requirements.gaps.enumerated()), id: \.offset) { _, gap in
                        line(mark: "•") { Text(verbatim: gap) }
                    }
                }
            } else if let pageReview {
                sectionStatus(
                    "Scope check", icon: .requirementsUnchecked, id: "pr-review-scope-status", state: pageReview.scope
                )
            }
            if let summary {
                proofAndTests(summary)
                writingAndPoints(summary)
            } else if let pageReview {
                sectionStatus(
                    "Summary", icon: .whatItDoes, id: "pr-review-summary-status", state: pageReview.summary
                )
            }
            if let pageReview {
                keyLines(pageReview)
            }
        }
    }

    @ViewBuilder private func reviewNotice(_ notice: String, url: URL?) -> some View {
        if let url {
            Link(destination: url) {
                Text(verbatim: notice)
                    .underline()
                    .frame(minHeight: PRStyle.controlHeight)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("pr-review-ai-settings")
        } else {
            Text(verbatim: notice)
                .foregroundStyle(Color.inkQuiet)
                .accessibilityIdentifier("pr-review-status")
        }
    }

    @ViewBuilder private func riskAndBugs(_ summary: PRKeyLines.Summary) -> some View {
        part(summary.riskTitle, icon: riskIcon(summary), tone: riskTone(summary), id: "key-lines-summary-risk") {
            if !summary.riskWhy.isEmpty {
                line { Text(summary.riskWhy).foregroundStyle(Color.inkQuiet) }
            }
        }
        part(
            summary.bugsTitle, icon: summary.bugs.isEmpty ? .ok : .bugsFound,
            tone: summary.bugs.isEmpty ? .toneGood : .toneBad, id: "key-lines-summary-bugs"
        ) {
            ForEach(summary.bugs) { bug in
                Button { showBug(bug.asItem) } label: {
                    line {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: "\(bug.path):\(bug.line)")
                                .font(.appCaption.monospaced())
                                .foregroundStyle(Color.inkQuiet)
                            Text(bug.why)
                                .foregroundStyle(Color.toneBad)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("key-lines-summary-bug-\(bug.id)")
            }
        }
    }

    @ViewBuilder private func proofAndTests(_ summary: PRKeyLines.Summary) -> some View {
        if let proof = summary.proof {
            part(
                proof.holds ? "Proof holds" : "Proof gaps",
                icon: proof.holds ? .proofHolds : .proofFails,
                tone: proof.holds ? .toneGood : .toneBad,
                id: "key-lines-summary-proof"
            ) {
                if let evidence = proof.evidence, !evidence.isEmpty {
                    line { Text(evidence).foregroundStyle(Color.inkQuiet) }
                }
            }
        }
        if let tests = summary.tests, let title = tests.title {
            part(
                title, icon: testsIcon(tests.quality), tone: testsTone(tests.quality),
                id: "key-lines-summary-tests"
            ) {
                if let evidence = tests.evidence, !evidence.isEmpty {
                    line { Text(evidence).foregroundStyle(Color.inkQuiet) }
                }
            }
        }
    }

    @ViewBuilder private func writingAndPoints(_ summary: PRKeyLines.Summary) -> some View {
        if let slop = summary.slop, slop.isSlop {
            part("Reads as AI slop", icon: .aiSlop, tone: .toneBad, id: "key-lines-summary-slop") {
                ForEach(Array(slop.tells.enumerated()), id: \.offset) { _, tell in
                    line(mark: "•") { Text(verbatim: tell) }
                }
            }
        }
        if !summary.points.isEmpty {
            part("What this does", icon: .whatItDoes, tone: .inkQuiet, id: "key-lines-summary-points") {
                ForEach(Array(summary.points.enumerated()), id: \.offset) { _, point in
                    line(mark: "•") { Text(verbatim: point) }
                }
            }
        }
    }

    @ViewBuilder private func keyLines(_ review: PRReviewCardDetails) -> some View {
        if review.keyLines == .ready, let count = review.keyLineCount {
            part("Key lines", icon: .lineNumbers, tone: .inkQuiet, id: "pr-review-key-lines") {
                if count == 0 {
                    line { Text("No key lines found").foregroundStyle(Color.inkQuiet) }
                } else if let showKeyLines {
                    line {
                        Button(action: showKeyLines) {
                            HStack(spacing: Space.xs) {
                                Text(count == 1 ? "View 1 key line" : "View \(count) key lines")
                                Image(.drillIn).font(.appCaption).accessibilityHidden(true)
                            }
                            .frame(minHeight: PRStyle.controlHeight)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityIdentifier("pr-review-open-key-lines")
                    }
                } else {
                    line { Text(count == 1 ? "1 key line" : "\(count) key lines").foregroundStyle(Color.inkQuiet) }
                }
            }
        } else {
            sectionStatus("Key lines", icon: .lineNumbers, id: "pr-review-key-lines-status", state: review.keyLines)
        }
    }

    @ViewBuilder private func sectionStatus(
        _ title: String, icon: AppIcon, id: String, state: PRReviewSectionStatus
    ) -> some View {
        let status: (words: String, tone: Color)? = switch state {
        case .ready, .hidden: nil
        case .generating: ("Generating…", .inkQuiet)
        case .failed: ("Generation failed", .toneBad)
        }
        if let status {
            part(title, icon: icon, tone: status.tone, id: id) {
                line { Text(verbatim: status.words).foregroundStyle(Color.inkQuiet) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: status.words))
            .accessibilityIdentifier(id)
        }
    }

    private func requirementsIcon(_ state: String) -> AppIcon {
        switch state {
        case "fits": .requirementsMet
        case "mismatch": .requirementsMismatch
        default: .requirementsUnchecked
        }
    }

    private func requirementsTone(_ state: String) -> Color {
        switch state {
        case "fits": .toneGood
        case "mismatch": .toneBad
        default: .inkQuiet
        }
    }

    private func riskIcon(_ summary: PRKeyLines.Summary) -> AppIcon {
        summary.risk == "low" ? .riskLow : .risk
    }

    private func riskTone(_ summary: PRKeyLines.Summary) -> Color {
        switch summary.risk {
        case "high": .toneBad
        case "medium": .toneWaiting
        default: .toneGood
        }
    }

    private func testsIcon(_ quality: String) -> AppIcon {
        switch quality {
        case "real": .testsReal
        case "mirror": .testsMirror
        case "missing": .testsMissing
        case "not_applicable": .testsNotApplicable
        default: .testsReal
        }
    }

    private func testsTone(_ quality: String) -> Color {
        switch quality {
        case "real": .toneGood
        case "mirror": .toneWaiting
        case "missing": .toneBad
        case "not_applicable": .inkQuiet
        default: .inkQuiet
        }
    }

    /// A heading, its icon in its tone, and what it holds under it.
    private func part(
        _ title: String, icon: AppIcon, tone: Color, id: String, @ViewBuilder holds: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Label {
                Text(verbatim: title)
            } icon: {
                // A size under the body's, so the widest of them (the bug, the list) fits the icons' column and every
                // heading's words start where the lines' do: at the body's size those two pushed their words right.
                Image(icon).font(.appCaption.weight(.semibold)).foregroundStyle(tone)
            }
            .labelStyle(.iconText)
            .font(.appSubheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(id)
            holds()
        }
    }

    /// A line under a heading, in the words' column: `mark`, a bullet, sits in the icons' column.
    private func line(mark: String = "", @ViewBuilder words: () -> some View) -> some View {
        Label(title: words) {
            Text(verbatim: mark).foregroundStyle(Color.inkQuiet)
        }
        .labelStyle(.iconText)
        .font(.appFootnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
