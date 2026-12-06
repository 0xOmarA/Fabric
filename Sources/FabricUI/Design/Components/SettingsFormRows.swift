internal import AppKit
internal import FabricComponents
package import SwiftUI

/// The rows of DESIGN.md C69, Slack's Preferences idiom: one stacked, left-aligned column, sentence-case labels with no
/// colon, every control a system control in the content layer. W14.9 builds each pane's content from these; sheets
/// [C67] use them for settings-like forms. Settings text follows the system's text settings, not `TranscriptScale`.
package enum PreferencesRows {
    /// The measure of a Settings pane (3.24).
    package static var measure: CGFloat { SettingsWindowMetrics.measure }
}

/// A sheet control below its label. The sheet supplies navigation and the control keeps its native editing and actions.
struct LabeledSheetField<Content: View>: View {
    /// The field's visible label.
    private let title: String
    /// The styled control, including its accessible name.
    private let content: Content
    /// Optional validation after the field.
    private let validation: PrefsErrorLine?

    /// Lays out the supplied control and any validation in their reading order.
    init(_ title: String, validation: PrefsErrorLine? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.validation = validation
    }

    /// Lays out the kit row with the app's typography.
    var body: some View {
        LabeledFormRow(
            style: .sheetField, label: PrefsText(title, role: .prefsLabel, colour: .fixed(.bodyText)),
            confirmation: nil as EmptyView?, validation: validation, help: nil as EmptyView?
        ) {
            content
        }
    }
}

/// The same sheet row with the native secure control and its matching spoken label.
extension LabeledSheetField where Content == PrefsSecureInput {
    /// Keeps the secure field's content type and any existing limit and validation.
    init(
        _ title: String, secure text: Binding<String>, content: NSTextContentType, limit: EntryLimit? = nil, validation: PrefsErrorLine? = nil,
        placeholder: String? = nil
    ) {
        self.init(title, validation: validation) {
            PrefsSecureInput(title, text: text, content: content, limit: limit, placeholder: placeholder)
        }
    }
}

/// A section (C69): the title in 15/20 Bold, an optional description 4 pt under it in 15/22 `prefsDescriptionText`, 12 pt to the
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
    /// Whether the section opens its pane, which titles it in Slack's larger opening heading.
    @Environment(\.formSectionLeads) private var stackLeads
    /// Whether the pane says this section opens it.
    private let opens: Bool
    /// Whether the title takes the opening heading.
    private var leads: Bool { opens || stackLeads }

    /// A section titled `title`.
    package init(_ title: String, description: String? = nil, hasRows: Bool = true, leads: Bool = false, @ViewBuilder content: () -> Content) {
        self.opens = leads
        self.title = title
        self.description = description
        self.hasRows = hasRows
        self.content = content()
    }

    /// The section, or nothing when no row is present.
    package var body: some View {
        FormSection(
            hasRows: hasRows,
            description: description.map {
                PrefsText($0, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                    .padding(.vertical, ChoiceRowMetrics.lineInset)
            }
        ) {
            // Slack's legend centres its text in the line, as the choice rows do.
            PrefsText(title, role: leads ? .prefsLeadTitle : .prefsSectionTitle, colour: .fixed(.bodyText))
                .padding(.vertical, ChoiceRowMetrics.lineInset)
        } content: {
            content
        }
    }
}

/// A pane assembled from complete Settings sections with the shared rule between adjacent groups.
package struct PrefsSectionStack<Content: View>: View {
    /// The current Settings contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The pane's sections.
    private let content: Content

    /// Supplies the visible sections in reading order.
    package init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// Applies the Settings hairline to the kit's section stack.
    package var body: some View {
        FormSectionStack(ink: Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast))) { content }
    }
}

/// The 1 pt `hairline` across the measure between sections, with 24 pt above and below.
package struct PrefsSectionDivider: View {
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A divider.
    package init() {}

    /// The space above and below the hairline (C69).
    package static var spacing: CGFloat { FormSectionMetrics.breakGap }

    /// The hairline.
    package var body: some View {
        FormSectionBreak(ink: Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast)))
    }
}

/// The space between the groups of one Slack Preferences section, with no hairline: Slack's Notifications pane runs "How
/// to notify you", "What to notify you about" and "Channel keywords" one under another 24 pt apart and rules off only
/// the sections after them (`preferences/003`, `005`, `010`), so a checkbox's box ends 35.5 pt above the next group's
/// cap, as Slack's does.
package struct PrefsGroupGap: View {
    /// A gap.
    package init() {}

    /// The space between two groups (C69).
    package static var spacing: CGFloat { FormSectionMetrics.breakGap }

    /// The space.
    package var body: some View {
        FormSectionBreak()
    }
}

/// A pop-up row (C69): 6 pt from the row label to the 36 pt native select, with help 4 pt below it. The select
/// fits its widest item within the range from 240 pt to the Settings measure. A section title can supply the label.
package struct PrefsPopUpRow: View {
    /// The title that names the select.
    let label: String
    /// Whether the row draws its own title.
    private let showsLabel: Bool
    /// The items' titles.
    let items: [String]
    /// The chosen item.
    @Binding var selection: Int
    /// The help line.
    let help: String?
    /// Whether the select is Slack's device select.
    private var device = false
    /// The enclosing control size, used where the row supplies its own label.
    @Environment(\.controlSize) private var controlSize

    /// A pop-up row that draws its own label.
    package init(_ label: String, items: [String], selection: Binding<Int>, help: String? = nil) {
        self.init(label: label, items: items, selection: selection, help: help, showsLabel: true)
    }

    /// A pop-up row named by its section title, which also names the control for accessibility.
    init(label: String, items: [String], selection: Binding<Int>, help: String?) {
        self.init(label: label, items: items, selection: selection, help: help, showsLabel: false)
    }

    /// Places the select below the row label when one is present and keeps help under the select.
    private init(label: String, items: [String], selection: Binding<Int>, help: String?, showsLabel: Bool) {
        self.label = label
        self.showsLabel = showsLabel
        self.items = items
        _selection = selection
        self.help = help
    }

    /// The row.
    package var body: some View {
        LabeledFormRow(
            style: .select,
            label: showsLabel ? PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText)) : nil,
            help: help.map { PrefsText($0, role: .prefsHelp, colour: .fixed(.metaText)) }
        ) {
            PopUpButton(items: items, selection: $selection, device: device)
                .controlSize(showsLabel ? controlSize : .large)
                .frame(minWidth: PrefsSelectButton.minimumWidth, maxWidth: PreferencesRows.measure, alignment: .leading)
                .fixedSize().accessibilityLabel(label)
        }
    }
}

extension PrefsPopUpRow {
    /// The row with Slack's device select, the whole measure wide on the raised fill.
    func deviceSelect() -> Self {
        var row = self
        row.device = true
        return row
    }
}

/// The section-title initializer of `PrefsPopUpRow` used by Camera and Text Size.
typealias SectionPopUpRow = PrefsPopUpRow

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
        LabeledFormRow(
            style: .value, label: PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText)), help: nil as EmptyView?
        ) {
            PrefsText(value, role: .prefsBody, colour: .fixed(.bodyText)).textSelection(.enabled)
        }
    }
}
