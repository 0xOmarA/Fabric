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
        let controller = NSHostingController(rootView: Self())
        controller.sizingOptions = []
        return controller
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
                    FormSection(hasRows: true, description: nil as PrefsText?) {
                        PrefsText(section, role: .prefsLabel, colour: .fixed(.bodyText)).accessibilityAddTraits(.isHeader)
                    } content: {
                        ForEach(rows.filter { $0.section == section }) { row in
                            HStack {
                                PrefsText(row.title, role: .prefsBody, colour: .fixed(.bodyText))
                                Spacer()
                                Self.caps(of: row)
                            }
                            .padding(.vertical, 4)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.title + ", " + row.keys)
                            .accessibilityIdentifier("fabric.shortcut.help." + row.id)
                        }
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.leading, SettingsWindowMetrics.leadingInset)
            .padding(.trailing, SettingsWindowMetrics.inset)
            .padding(.vertical, SettingsWindowMetrics.top)
        }
        .accessibilityLabel(L10n.shortcutsTitle())
    }

    /// A row's keys as key caps in the trailing column, its shortcuts joined by "or"; "Unassigned" for none.
    @ViewBuilder
    static func caps(of row: ShortcutCatalog.Row) -> some View {
        if row.caps.isEmpty {
            PrefsText(row.keys, role: .prefsBody, colour: .fixed(.metaText))
        } else {
            HStack(spacing: FabricMetric[.space6]) {
                ForEach(Array(row.caps.enumerated()), id: \.offset) { index, shortcut in
                    if index > 0 {
                        PrefsText(L10n.shortcutsOr(), role: .prefsHelp, colour: .fixed(.metaText))
                    }
                    HStack(spacing: FabricMetric[.space4]) {
                        ForEach(Array(shortcut.enumerated()), id: \.offset) { _, key in
                            PrefsKeyCap(key)
                        }
                    }
                }
            }
        }
    }
}
