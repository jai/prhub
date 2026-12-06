import PRKitCore
import PRKitDesign
import SwiftUI

/// Who a PR is from, then its branch and base on a line of their own. A bot's PR leads with the person it was opened for,
/// and the bot is a quiet chip after them: the agent Linear delegated the ticket to, as Linear has it, then the account
/// that opened the PR.
struct PRByline: View {
    let detail: PullRequestDetail
    @Environment(\.compactViewport) private var compactViewport
    // Under the person's name: past their face, scaling with `PRAvatar`.
    #if os(macOS)
        private var avatarWidth: CGFloat {
            20 * MacTextSize.layoutScale
        }
    #else
        @ScaledMetric(relativeTo: .caption2) private var avatarWidth: CGFloat = 20
    #endif

    private var branchIndent: CGFloat {
        compactViewport.usesTightHorizontalChrome ? 0 : avatarWidth + Space.xs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            // At a large text size the chip goes under the person.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.xs) { who }
                VStack(alignment: .leading, spacing: Space.xs) { who }
            }
            branchLine
                .padding(.leading, branchIndent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(detail.byline) wants \(detail.headBranch) in \(detail.base)")
        .accessibilityIdentifier("pr-author")
    }

    private var branchLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.xs) {
                branchPill(detail.headBranch)
                Text("→")
                    .font(.appCaption2)
                    .foregroundStyle(Color.inkQuiet)
                branchPill(detail.base)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                branchPill(detail.headBranch)
                HStack(spacing: Space.xs) {
                    Text("→")
                        .font(.appCaption2)
                        .foregroundStyle(Color.inkQuiet)
                    branchPill(detail.base)
                }
            }
        }
    }

    private func branchPill(_ name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.controlRadius, style: .continuous)
        return Text(name)
            .font(.app(.caption2, design: .monospaced))
            .foregroundStyle(Color.ink)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xxs)
            .background(Color.groundFill, in: shape)
            .overlay {
                shape
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder private var who: some View {
        if let person = detail.requesterShortName {
            HStack(spacing: Space.xs) {
                PRAvatar(author: detail.bylineAvatar)
                Text(person)
                    .font(.appCaption.weight(.semibold))
                Text("via")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            bot
        } else if detail.agent != nil {
            bot
        } else {
            HStack(spacing: Space.xs) {
                PRAvatar(author: detail.author)
                Text(detail.byline)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
    }

    private var bot: some View {
        let login = detail.author?.login ?? "ghost"
        return HStack(spacing: Space.xs) {
            PRAvatar(author: detail.agent ?? detail.author)
            if let agent = detail.agent {
                Text(agent.login)
                    .font(.appCaption.weight(.semibold))
                    .layoutPriority(1)
                Text("· \(login)")
                    .font(.appCaption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("\(login) (bot)")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .padding(Space.xxs)
        .padding(.trailing, Space.xs)
        .background(Color.groundFill, in: Capsule())
    }
}
