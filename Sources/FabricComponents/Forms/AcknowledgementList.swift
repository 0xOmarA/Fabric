package import SwiftUI

/// A consent can count independently identified policies that happen to have the same visible name or link.
package struct AcknowledgementList<Item: Identifiable, Row: View>: View {
    /// The server's policies in their offered order.
    private let items: [Item]
    /// The IDs that the user has acknowledged.
    @Binding private var selection: Set<Item.ID>
    /// The controls and policy content supplied by the sheet.
    private let row: (Item, Binding<Bool>) -> Row

    /// A list of independently selectable policies.
    package init(_ items: [Item], selection: Binding<Set<Item.ID>>, @ViewBuilder row: @escaping (Item, Binding<Bool>) -> Row) {
        self.items = items
        _selection = selection
        self.row = row
    }

    /// The 4 pt separation preserves the terms sheet's measured fit.
    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items) { item in
                row(item, Binding(
                    get: { selection.contains(item.id) },
                    set: { acknowledged in
                        if acknowledged {
                            selection.insert(item.id)
                        } else {
                            selection.remove(item.id)
                        }
                    }))
            }
        }
    }
}

/// The measured link inset and the acceptance requirement shared by consent lists.
nonisolated package enum AcknowledgementListLayout {
    /// A policy's link starts under its label after the checkbox.
    package static let linkInset: CGFloat = 26

    /// Every currently offered policy must be represented by its own ID.
    package static func allAgreed<Item: Identifiable>(_ items: [Item], selection: Set<Item.ID>) -> Bool {
        items.allSatisfy { selection.contains($0.id) }
    }
}
