package import SwiftUI

/// The row and footer spacing of a Settings list card (DESIGN.md C69).
nonisolated package enum FormListCardMetrics {
    /// Inset before a row's visible label.
    package static let rowInset: CGFloat = 12
    /// The footer starts this far below the card.
    package static let footerGap: CGFloat = 8
    /// The usual card row height before taller content is fitted.
    fileprivate static let minimumRowHeight: CGFloat = 36
    /// The gap between row content and its optional removal action.
    fileprivate static let rowActionGap: CGFloat = 8
    /// The trailing inset when a full-size remove target is visible.
    fileprivate static let removalInset: CGFloat = 6
    /// The border and row separators have the same thickness.
    fileprivate static let ruleWidth: CGFloat = 1
}

/// A Settings list card measures the same rows, border and footer at every placement. The caller supplies the row's
/// content and live actions, the empty view and the current colours.
package struct FormListCard<Item, Row: View, Empty: View, Footer: View>: View {
    /// The current rows in reading order.
    private let items: [Item]
    /// Distance from the leading edge to each separator.
    private let dividerInset: CGFloat
    /// The list's card and rule colours.
    private let surface: Color
    /// The appearance's edge and separator colour.
    private let edge: Color
    /// The established corner radius of a populated card.
    private let radius: CGFloat
    /// The radius of the caller's empty well.
    private let emptyRadius: CGFloat
    /// The empty well, with its explanation.
    private let empty: Empty
    /// The action under the card, when available.
    private let footer: Footer?
    /// The row factory.
    private let row: (Item) -> Row

    /// Fits the current list or empty well and places its optional action below.
    package init(
        _ items: [Item], dividerInset: CGFloat, surface: Color, edge: Color, radius: CGFloat, emptyRadius: CGFloat,
        @ViewBuilder empty: () -> Empty, footer: Footer?, @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.items = items
        self.dividerInset = dividerInset
        self.surface = surface
        self.edge = edge
        self.radius = radius
        self.emptyRadius = emptyRadius
        self.empty = empty()
        self.footer = footer
        self.row = row
    }

    /// Only populated cards draw a frame. A footer stays below the current card or empty well.
    package var body: some View {
        VStack(alignment: .leading, spacing: FormListCardMetrics.footerGap) {
            if items.isEmpty {
                empty.frame(maxWidth: FormSectionMetrics.measure)
                    .clipShape(RoundedRectangle(cornerRadius: emptyRadius, style: .continuous))
            } else {
                card
            }
            if let footer {
                footer
            }
        }
        .frame(maxWidth: FormSectionMetrics.measure, alignment: .leading)
    }

    /// Each pair of adjacent rows has one separator aligned to the content supplied by the caller.
    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                row(item)
                if index < items.count - 1 {
                    Rectangle().fill(edge).frame(height: FormListCardMetrics.ruleWidth).padding(.leading, dividerInset)
                }
            }
        }
        .frame(maxWidth: FormSectionMetrics.measure)
        .background(surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(edge, lineWidth: FormListCardMetrics.ruleWidth))
    }
}

/// A Settings card row fits a label and, when enabled by the caller, its trailing remove action.
package struct FormListCardRow<Label: View, Removal: View>: View {
    /// The row's displayed information and interactions.
    private let label: Label
    /// The remove control, when offered.
    private let removal: Removal?

    /// Gives the supplied label and removal action their measured room.
    package init(removal: Removal?, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.removal = removal
    }

    /// A label fills the space until the optional removal action and the trailing inset.
    package var body: some View {
        HStack(spacing: FormListCardMetrics.rowActionGap) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            if let removal {
                removal
            }
        }
        .padding(.leading, FormListCardMetrics.rowInset)
        .padding(.trailing, removal == nil ? FormListCardMetrics.rowInset : FormListCardMetrics.removalInset)
        .frame(maxWidth: .infinity, minHeight: FormListCardMetrics.minimumRowHeight, alignment: .leading)
    }
}
