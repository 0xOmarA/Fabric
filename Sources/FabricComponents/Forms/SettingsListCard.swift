public import SwiftUI

/// The C69 list and empty card use the same measured column.
nonisolated package enum SettingsListCardMetrics {
    /// A populated list's leading and ordinary trailing insets.
    package static var rowInset: CGFloat { SurfaceInterior.listEntry(trailingAction: false).leading }
    /// A remove action's target.
    package static let removeTarget: CGFloat = 24
    /// The remove mark within its target.
    package static let removeGlyph: CGFloat = 13
    /// The gap below the list before an add action.
    package static let addGap: CGFloat = 8
    /// Separation between adjacent content, measurements and controls within a list entry.
    package static let inlineGap: CGFloat = 8
    /// The empty well's minimum height.
    package static var emptyHeight: CGFloat { SurfaceInterior.emptyNotice.minimumHeight }
    /// The empty well's corners.
    package static let emptyRadius: CGFloat = 8
    /// The decorative mark's size.
    package static let emptyMark: CGFloat = 18
    /// The gap between the empty mark and copy.
    static let emptyGap: CGFloat = 13
}

/// One list card with the host's content and available independent remove actions.
@_spi(FabricRenderer) public struct SettingsListCard<Item, ID: Hashable, Row: View, Remove: View, Placeholder: View>: View {
    /// The current row titles in reading order.
    private let rows: [Item]
    /// Stable identity used for refresh, reordering and separators.
    private let id: KeyPath<Item, ID>
    /// Corner radius of the populated Settings surface (C69).
    private var radius: CGFloat { 12 }
    /// The current surface and separator roles.
    private let colours: (fill: Color, edge: Color)
    /// Renders each existing row.
    private let row: (Item) -> Row
    /// The optional available action for a row.
    private let remove: (Item) -> Remove?
    /// Content shown with an empty list.
    private let placeholder: Placeholder

    /// The caller owns row identity and action availability. The card sets the geometry.
    public init(
        rows: [Item], id: KeyPath<Item, ID>, colours: (fill: Color, edge: Color),
        placeholder: Placeholder, row: @escaping (Item) -> Row, remove: @escaping (Item) -> Remove?
    ) {
        self.rows = rows
        self.id = id
        self.colours = colours
        self.placeholder = placeholder
        self.row = row
        self.remove = remove
    }

    /// The widest the content runs.
    @Environment(\.formMeasure) private var formMeasure

    /// Empty and populated states share the same maximum width.
    public var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                placeholder
            } else {
                ForEach(rows, id: id) { item in
                    let action = remove(item)
                    let interior = SurfaceInterior.listEntry(trailingAction: action != nil)
                    interior.fitting {
                        HStack(spacing: SettingsListCardMetrics.inlineGap) {
                            row(item).frame(maxWidth: .infinity, alignment: .leading)
                            action
                        }
                    }
                    if item[keyPath: id] != rows.last?[keyPath: id] {
                        Rectangle().fill(colours.edge).frame(height: FormSectionMetrics.ruleHeight)
                            .padding(.leading, interior.leading)
                    }
                }
            }
        }
        .padding(rows.isEmpty ? 0 : FormSectionMetrics.ruleHeight)
        .frame(maxWidth: formMeasure)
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
        SurfaceInterior.emptyNotice.fitting {
            HStack(spacing: SettingsListCardMetrics.emptyGap) {
                Image(nsImage: mark ?? NSImage()).renderingMode(.template).foregroundStyle(ink).accessibilityHidden(true)
                label
            }
        }
        .background(RoundedRectangle(cornerRadius: SettingsListCardMetrics.emptyRadius, style: .continuous).fill(fill))
    }
}
