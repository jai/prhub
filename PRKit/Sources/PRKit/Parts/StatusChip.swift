import PRKitCore
import PRKitDesign
import SwiftUI

/// A small tinted capsule for a state word such as `written` or `ack pending`, or a flagged ticket warning.
public struct StatusChip: View {
    public let text: String
    public let icon: AppIcon?
    public let tint: Color

    public init(text: String, icon: AppIcon? = nil, tint: Color) {
        self.text = text
        self.icon = icon
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: Space.xs) {
            if let icon {
                Image(icon)
                    .accessibilityHidden(true)
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.appCaption2.weight(.semibold))
        .padding(.horizontal, ChipStyle.horizontal)
        .padding(.vertical, ChipStyle.vertical)
        .foregroundStyle(tint)
        .background(tint.opacity(PRStyle.toneGroundOpacity), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tint.opacity(PRStyle.chipBorderOpacity), lineWidth: PRStyle.hairline)
                .allowsHitTesting(false)
        }
    }
}
