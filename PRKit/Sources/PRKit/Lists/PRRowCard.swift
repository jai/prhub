import PRKitDesign
import SwiftUI

/// What a card's states do to it (DESIGN.md, PR card). At rest it is its ground alone. Under the pointer, and while its
/// PR is the one open beside the list, the ground lifts by `groundHover`; the open one is also marked down its
/// leading edge.
struct PRRowCardLook: Equatable {
    var isHovered = false
    var isSelected = false

    /// The ground carries the hover fill.
    var isLifted: Bool {
        isHovered || isSelected
    }

    /// The accent down the leading edge.
    var showsMark: Bool {
        isSelected
    }
}

extension EnvironmentValues {
    /// The card a `PrListBlock` is on (`PRRowCard`). The card draws the ground, so the block draws none of its own and
    /// its avatar backs itself with the card's. `nil` where a block lies on the page across its width: the phone, the
    /// iPad, and a host's own lists.
    @Entry var prRowCard: PRRowCardLook?
}

/// A card's ground with its state's lift: what the card draws, and what a part on it backs itself with to cover what
/// runs under it (an avatar over the rail).
struct PRRowGround: View {
    let look: PRRowCardLook

    var body: some View {
        Color.groundCard
            .overlay {
                if look.isLifted {
                    Color.groundHover
                }
            }
    }
}

/// One PR and its tickets on a card of their own, on the list's page (`Color.groundList`), with a leading semantic
/// triage stripe and clean rounded card chrome across iPhone, iPad, and macOS (DESIGN.md, PR card).
///
/// What is on the card is not clipped to it: a keyboard focus ring around its PR or its ticket line is drawn whole.
struct PRRowCard<Content: View>: View {
    /// Its PR is the one open beside the list.
    let isSelected: Bool
    /// Leading semantic stripe colour (red/amber/green/merged); overridden by `Color.accentColor` while selected.
    var accentTone: Color?
    /// Fades the semantic stripe alongside an answered/decided PR row.
    var isFaded = false
    @ViewBuilder let content: Content
    @State private var isHovered = false
    @Environment(\.compactViewport) private var compactViewport

    private var look: PRRowCardLook {
        PRRowCardLook(isHovered: isHovered, isSelected: isSelected)
    }

    private var stripeColor: Color? {
        if look.showsMark {
            return .accentColor
        }
        return accentTone?.opacity(isFaded ? PrListGrid.fadedOpacity : 1)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PRStyle.cardRadius, style: .continuous)
        content
            .environment(\.prRowCard, look)
            .background {
                PRRowGround(look: look)
                    .overlay(alignment: .leading) {
                        if let stripeColor {
                            stripeColor
                                .frame(width: PRStyle.accentStripeWidth)
                        }
                    }
                    .clipShape(shape)
            }
            .overlay {
                shape
                    .strokeBorder(Color.line, lineWidth: PRStyle.hairline)
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .animation(AppMotion.press, value: isHovered)
            .animation(AppMotion.swap, value: isSelected)
            .padding(.horizontal, compactViewport.usesTightHorizontalChrome ? Space.sm : Space.lg)
    }
}

extension View {
    /// A row of the PRs list, framed in a standardized `PRRowCard` with optional semantic leading accent stripe across
    /// iPhone, iPad, and macOS.
    func prListRow(isSelected: Bool, accentTone: Color? = nil, isFaded: Bool = false) -> some View {
        PRRowCard(isSelected: isSelected, accentTone: accentTone, isFaded: isFaded) { self }
    }

    /// A block's own ground: `groundCard` when standalone, or transparent inside a `PRRowCard`, which draws the ground.
    func blockGround() -> some View {
        modifier(PRBlockGround())
    }

    /// Backs an avatar with the ground it is on.
    func avatarGround() -> some View {
        modifier(PRAvatarGround())
    }
}

private struct PRBlockGround: ViewModifier {
    @Environment(\.prRowCard) private var card

    func body(content: Content) -> some View {
        content.background(card == nil ? Color.groundCard : Color.clear)
    }
}

private struct PRAvatarGround: ViewModifier {
    @Environment(\.prRowCard) private var card

    func body(content: Content) -> some View {
        content.background {
            PRRowGround(look: card ?? PRRowCardLook())
                .clipShape(.circle)
        }
    }
}
