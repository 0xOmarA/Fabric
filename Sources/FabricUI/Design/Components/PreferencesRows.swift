package import AppKit
package import SwiftUI

/// The rows of DESIGN.md C69, Slack's Preferences idiom: one stacked, left-aligned column, sentence-case labels with no
/// colon, every control a system control in the content layer. W14.9 builds each pane's content from these; sheets
/// [C67] use them for settings-like forms. Settings text follows the system's text settings, not `TranscriptScale`.
package enum PreferencesRows {
    /// The measure of a Settings pane (3.24).
    package static let measure: CGFloat = 496
}

/// A section (C69): the title in 15/20 Bold, an optional description 4 pt under it in 13/18 `metaText`, 12 pt to the
/// first control. A section whose every row is absent is absent with its title and hairline: pass no rows and it
/// draws nothing (`emptySectionsLeaveNoHeadingOrHairline`).
package struct PrefsSection<Content: View>: View {
    /// The title.
    let title: String
    /// The description.
    let description: String?
    /// Whether any row is present.
    let hasRows: Bool
    /// The rows.
    let content: Content

    /// A section titled `title`.
    package init(_ title: String, description: String? = nil, hasRows: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.description = description
        self.hasRows = hasRows
        self.content = content()
    }

    /// The section, or nothing when no row is present.
    package var body: some View {
        if hasRows {
            VStack(alignment: .leading, spacing: 0) {
                PrefsText(title, role: .prefsSectionTitle, colour: .fixed(.bodyText))
                if let description {
                    PrefsText(description, role: .prefsDescription, colour: .fixed(.metaText)).padding(.top, 4)
                }
                content.padding(.top, 12)
            }
            .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }
}

/// The 1 pt `hairline` across the measure between sections, with 24 pt above and below.
package struct PrefsSectionDivider: View {
    /// A divider.
    package init() {}

    /// The hairline.
    package var body: some View {
        Rectangle().fill(Color(nsColor: FabricColor.color(.hairline))).frame(height: 1).padding(.vertical, 24)
            .frame(maxWidth: PreferencesRows.measure)
    }
}

/// Text in a role of 2.2 and a colour role, with the role's exact line height.
package struct PrefsText: View {
    /// The text.
    let text: String
    /// The type role.
    let role: TextRole
    /// The colour role.
    let colour: PaintRole

    /// Text in `role` and `colour`.
    package init(_ text: String, role: TextRole, colour: PaintRole) {
        self.text = text
        self.role = role
        self.colour = colour
    }

    /// The text.
    package var body: some View {
        let style = role.style
        let font = FabricFont.font(role)
        let extra = max(0, (style.lineHeight() ?? font.ascender - font.descender + font.leading) - (font.ascender - font.descender + font.leading))
        Text(text).font(Font(font)).foregroundStyle(Color(nsColor: FabricColor.color(colour))).lineSpacing(extra)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A checkbox row (C69): a regular checkbox, its title in 14/20 `prefsBody`, help 2 pt under it in 12.5/17
/// `metaText` indented to the title; a dependent row is indented 20 pt and disabled while its parent is off.
package struct PrefsCheckboxRow: View {
    /// The title.
    let title: String
    /// The help line.
    let help: String?
    /// The value.
    @Binding var isOn: Bool
    /// Whether the row depends on a parent row.
    let dependsOnParent: Bool
    /// Whether the parent is on (a dependent row is disabled while it is off).
    let parentIsOn: Bool

    /// A checkbox row.
    package init(_ title: String, help: String? = nil, isOn: Binding<Bool>, dependsOnParent: Bool = false, parentIsOn: Bool = true) {
        self.title = title
        self.help = help
        _isOn = isOn
        self.dependsOnParent = dependsOnParent
        self.parentIsOn = parentIsOn
    }

    /// The row.
    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: $isOn) { PrefsText(title, role: .prefsBody, colour: .fixed(.bodyText)) }.toggleStyle(.checkbox)
            if let help {
                PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.leading, 20)
            }
        }
        .padding(.leading, dependsOnParent ? 20 : 0)
        .disabled(dependsOnParent && !parentIsOn)
        .padding(.bottom, 10)
    }
}

/// A pop-up row (C69): a `prefsLabel` line, 6 pt, an `NSPopUpButton` at `.large`, at least 240 pt and at most the
/// measure (a SwiftUI menu `Picker` ignores a wider frame on macOS), help 4 pt under it.
package struct PrefsPopUpRow: View {
    /// The label line.
    let label: String
    /// The items' titles.
    let items: [String]
    /// The chosen item.
    @Binding var selection: Int
    /// The help line.
    let help: String?

    /// A pop-up row.
    package init(_ label: String, items: [String], selection: Binding<Int>, help: String? = nil) {
        self.label = label
        self.items = items
        _selection = selection
        self.help = help
    }

    /// The row.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            PopUpButton(items: items, selection: $selection).controlSize(.large).frame(minWidth: 240, maxWidth: PreferencesRows.measure, alignment: .leading)
                .fixedSize().padding(.top, 6).accessibilityLabel(label)
            if let help {
                PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 4)
            }
        }
        .padding(.bottom, 10)
    }
}

/// An `NSPopUpButton` at the large control size, in SwiftUI.
struct PopUpButton: NSViewRepresentable {
    /// The items.
    let items: [String]
    /// The chosen item.
    @Binding var selection: Int

    /// The button.
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .large
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        return button
    }

    /// Updates the items and the selection, and holds the large size: SwiftUI hands a hosted control the
    /// environment's control size on every update, which would otherwise draw the 24 pt regular button.
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        button.controlSize = .large
        if button.itemTitles != items {
            button.removeAllItems()
            button.addItems(withTitles: items)
        }
        button.selectItem(at: selection)
        context.coordinator.selection = $selection
    }

    /// The coordinator that writes the choice back.
    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    /// Writes the chosen item back to the binding.
    @MainActor
    final class Coordinator: NSObject {
        /// The binding.
        var selection: Binding<Int>

        /// A coordinator for `selection`.
        init(selection: Binding<Int>) {
            self.selection = selection
        }

        /// The person chose an item.
        @objc func changed(_ sender: NSPopUpButton) {
            selection.wrappedValue = sender.indexOfSelectedItem
        }
    }
}

/// A value row (C69): a `prefsLabel` line over a read-only, selectable value in `prefsBody`.
package struct PrefsValueRow: View {
    /// The label.
    let label: String
    /// The value.
    let value: String

    /// A value row.
    package init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    /// The row.
    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            PrefsText(value, role: .prefsBody, colour: .fixed(.bodyText)).textSelection(.enabled)
        }
        .padding(.bottom, 10)
    }
}

/// A status line (C69): one sentence in `prefsDescription` ending with a period, with at most one push button.
package struct PrefsStatusLine: View {
    /// The sentence.
    let sentence: String
    /// The button's title and action.
    let button: PrefsButton?

    /// A status line.
    package init(_ sentence: String, button: PrefsButton? = nil) {
        self.sentence = sentence
        self.button = button
    }

    /// The line.
    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }

    /// The sentence and the button.
    @ViewBuilder private var content: some View {
        PrefsText(sentence, role: .prefsDescription, colour: .fixed(.metaText))
        if let button {
            Button(button.title, action: button.action).controlSize(.large).accessibilityLabel(button.title)
        }
    }
}

/// A push button of a row: its title and action.
package struct PrefsButton {
    /// The title.
    let title: String
    /// The action.
    let action: () -> Void

    /// A button.
    package init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }
}

/// A list card (C69): a bordered list as wide as the measure on `cardBackground`, a 1 pt `hairline` edge, radius 12,
/// rows separated by hairlines; empty, one centred line in `prefsDescription`, 64 pt tall.
package struct PrefsListCard<Row: View>: View {
    /// The rows' titles, in order.
    let rows: [String]
    /// The empty line.
    let empty: String
    /// One row's view.
    let row: (String) -> Row

    /// A list card.
    package init(rows: [String], empty: String, @ViewBuilder row: @escaping (String) -> Row) {
        self.rows = rows
        self.empty = empty
        self.row = row
    }

    /// The card.
    package var body: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                PrefsText(empty, role: .prefsDescription, colour: .fixed(.metaText)).frame(maxWidth: .infinity, minHeight: 64)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, title in
                    row(title).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    if index < rows.count - 1 {
                        Rectangle().fill(Color(nsColor: FabricColor.color(.hairline))).frame(height: 1).padding(.leading, 12)
                    }
                }
            }
        }
        .frame(maxWidth: PreferencesRows.measure)
        .background(Color(nsColor: FabricColor.color(.cardBackground)))
        .clipShape(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous).strokeBorder(Color(nsColor: FabricColor.color(.hairline)), lineWidth: 1))
    }
}

/// A quiet link (C69): `accent` text with no border and the link role, as Slack's Edit links.
package struct PrefsQuietLink: View {
    /// The title.
    let title: String
    /// The action.
    let action: () -> Void

    /// A quiet link.
    package init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    /// The link.
    package var body: some View {
        Button(action: action) { PrefsText(title, role: .prefsBody, colour: .fixed(.accent)) }.buttonStyle(.plain)
            .accessibilityAddTraits(.isLink)
    }
}

/// Key caps inside help text (C69): 12 pt text on a radius-4 rectangle of `reactionFill` with a 1 pt `hairline`.
package struct PrefsKeyCap: View {
    /// The key's name.
    let key: String

    /// A key cap.
    package init(_ key: String) {
        self.key = key
    }

    /// The cap.
    package var body: some View {
        Text(key).font(Font(FabricFont.font(size: 12, weight: .regular, design: .standard)))
            .foregroundStyle(Color(nsColor: FabricColor.color(.bodyText))).padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: FabricColor.color(.reactionFill))))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: FabricColor.color(.hairline)), lineWidth: 1))
    }
}
