internal import FabricComponents
internal import FabricStrings
package import AppKit
package import SwiftUI

/// The keyboard shortcut panel, grouped by the sections in the published list.
package struct ShortcutHelpView: View {
    /// The same current assignments as the menu and Settings use.
    private let bindings: ShortcutBindings

    /// A panel observing the app's live assignments.
    package init(bindings: ShortcutBindings = .shared) {
        self.bindings = bindings
    }

    /// Makes the AppKit window's content without exposing SwiftUI to the window owner.
    package static func controller() -> NSViewController {
        NSHostingController(rootView: Self())
    }

    /// The scrolling command list.
    package var body: some View {
        let rows = ShortcutCatalog.panelRows(bindings: bindings)
        let sections = rows.reduce(into: [String]()) { sections, row in
            if !sections.contains(row.section) { sections.append(row.section) }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: FormSectionMetrics.breakGap) {
                ForEach(sections, id: \.self) { section in
                    FormSection(hasRows: true, description: nil as Text?) {
                        Text(section).font(.headline).accessibilityAddTraits(.isHeader)
                    } content: {
                        ForEach(rows.filter { $0.section == section }) { row in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(row.title)
                                    if !row.available {
                                        Text(L10n.shortcutsUnsupported()).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(row.keys).monospaced().foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .padding(FormSectionMetrics.breakGap)
        }
        .accessibilityLabel(L10n.shortcutsTitle())
    }
}
