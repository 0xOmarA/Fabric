package import AppKit
package import SwiftUI

/// The C69 list and empty card use the same measured column.
nonisolated package enum SettingsListCardMetrics {
    /// A populated list's leading and ordinary trailing insets.
    package static let rowInset: CGFloat = 12
    /// A remove action's target.
    package static let removeTarget: CGFloat = 24
    /// The remove mark within its target.
    package static let removeGlyph: CGFloat = 13
    /// The gap below the list before an add action.
    package static let addGap: CGFloat = 8
    /// The card's minimum row height.
    static let rowHeight: CGFloat = 36
    /// The gap between the row and its actions.
    static let rowGap: CGFloat = 8
    /// The compact trailing inset behind the remove action.
    static let actionInset: CGFloat = 6
    /// The empty well's minimum height.
    package static let emptyHeight: CGFloat = 48
    /// The empty well's corners.
    package static let emptyRadius: CGFloat = 8
    /// The decorative mark's size.
    package static let emptyMark: CGFloat = 18
    /// The empty well's horizontal inset.
    static let emptyInset: CGFloat = 18
    /// The empty well's vertical inset.
    static let emptyVerticalInset: CGFloat = 10
    /// The gap between the empty mark and copy.
    static let emptyGap: CGFloat = 13
}

/// One list card with the host's content and available independent remove actions.
package struct SettingsListCard<Row: View, Remove: View, Placeholder: View>: View {
    /// The current row titles in reading order.
    private let rows: [String]
    /// Where each separator begins.
    private let dividerInset: CGFloat
    /// The populated card's radius.
    private let radius: CGFloat
    /// The current surface and separator roles.
    private let colours: (fill: Color, edge: Color)
    /// Renders each existing row.
    private let row: (String) -> Row
    /// The optional available action for a row.
    private let remove: ((String) -> Remove)?
    /// Content shown with an empty list.
    private let placeholder: Placeholder

    /// The caller owns row identity and action availability. The card sets the geometry.
    package init(
        rows: [String], dividerInset: CGFloat, radius: CGFloat, colours: (fill: Color, edge: Color),
        placeholder: Placeholder, row: @escaping (String) -> Row, remove: ((String) -> Remove)? = nil
    ) {
        self.rows = rows
        self.dividerInset = dividerInset
        self.radius = radius
        self.colours = colours
        self.placeholder = placeholder
        self.row = row
        self.remove = remove
    }

    /// Empty and populated states share the same maximum width.
    package var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                placeholder
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: SettingsListCardMetrics.rowGap) {
                        row(title).frame(maxWidth: .infinity, alignment: .leading)
                        if let remove {
                            remove(title)
                        }
                    }
                    .padding(.leading, SettingsListCardMetrics.rowInset)
                    .padding(.trailing, remove == nil ? SettingsListCardMetrics.rowInset : SettingsListCardMetrics.actionInset)
                    .frame(maxWidth: .infinity, minHeight: SettingsListCardMetrics.rowHeight, alignment: .leading)
                    if index < rows.count - 1 {
                        Rectangle().fill(colours.edge).frame(height: FormSectionMetrics.ruleHeight).padding(.leading, dividerInset)
                    }
                }
            }
        }
        .frame(maxWidth: FormSectionMetrics.measure)
        .background(rows.isEmpty ? Color.clear : colours.fill)
        .clipShape(RoundedRectangle(cornerRadius: rows.isEmpty ? SettingsListCardMetrics.emptyRadius : radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(rows.isEmpty ? Color.clear : colours.edge, lineWidth: FormSectionMetrics.ruleHeight))
    }
}

/// The full remove hit target within a Settings list.
package struct SettingsListRemoveMark: View {
    /// The symbol displayed inside the target.
    private let image: NSImage?
    /// The symbol's resolved ink.
    private let ink: Color

    /// Uses the list's existing mark and role.
    package init(image: NSImage?, ink: Color) {
        self.image = image
        self.ink = ink
    }

    /// The separate button can receive a press anywhere inside the square.
    package var body: some View {
        Image(nsImage: image ?? NSImage()).renderingMode(.template).foregroundStyle(ink)
            .frame(width: SettingsListCardMetrics.removeTarget, height: SettingsListCardMetrics.removeTarget).contentShape(Rectangle())
    }
}

/// The informational empty state of a C69 list.
package struct SettingsEmptyList<Label: View>: View {
    /// The mark which accompanies the sentence.
    private let mark: NSImage?
    /// The mark's resolved ink.
    private let ink: Color
    /// The well's resolved background.
    private let fill: Color
    /// The caller's sentence.
    private let label: Label

    /// Creates the empty well in the same text role as the surrounding form.
    package init(mark: NSImage?, ink: Color, fill: Color, @ViewBuilder label: () -> Label) {
        self.mark = mark
        self.ink = ink
        self.fill = fill
        self.label = label()
    }

    /// Places the decorative mark and the entire visible sentence in the well.
    package var body: some View {
        HStack(spacing: SettingsListCardMetrics.emptyGap) {
            Image(nsImage: mark ?? NSImage()).renderingMode(.template).foregroundStyle(ink).accessibilityHidden(true)
            label
        }
        .padding(.horizontal, SettingsListCardMetrics.emptyInset).padding(.vertical, SettingsListCardMetrics.emptyVerticalInset)
        .frame(maxWidth: .infinity, minHeight: SettingsListCardMetrics.emptyHeight, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: SettingsListCardMetrics.emptyRadius, style: .continuous).fill(fill))
    }
}
