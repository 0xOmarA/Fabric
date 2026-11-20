package import AppKit
package import FabricComponents
package import SwiftUI

/// The rows of DESIGN.md C69, Slack's Preferences idiom: one stacked, left-aligned column, sentence-case labels with no
/// colon, every control a system control in the content layer. W14.9 builds each pane's content from these; sheets
/// [C67] use them for settings-like forms. Settings text follows the system's text settings, not `TranscriptScale`.
package enum PreferencesRows {
    /// The measure of a Settings pane (3.24).
    package static let measure: CGFloat = 496
}

/// The display options' contrast the rows draw Fabric's own colours in.
extension EnvironmentValues {
    /// Under Increase Contrast every custom role of the rows takes its increased-contrast value (2.9.9): the list
    /// card's, example card's and key cap's edges and the section hairline the increased-contrast `hairline` (3.24).
    /// A Settings window under the system's setting already resolves in a high-contrast appearance; offscreen no
    /// appearance reports it, so the render harness sets this from its display options.
    @Entry package var fabricContrast: ContrastSetting = .standard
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
                    PrefsText(description, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.top, 4)
                }
                // One stack, padded once: padding a `@ViewBuilder` content of several rows pads each row, which set
                // checkbox rows 38 pt apart instead of Slack's 26 (`preferences/003`).
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .padding(.top, 12)
            }
            .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }
}

/// The 1 pt `hairline` across the measure between sections, with 24 pt above and below.
package struct PrefsSectionDivider: View {
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A divider.
    package init() {}

    /// The space above and below the hairline (C69).
    package static let spacing: CGFloat = 24

    /// The hairline.
    package var body: some View {
        Rectangle().fill(Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast))).frame(height: 1).padding(.vertical, Self.spacing)
            .frame(maxWidth: PreferencesRows.measure)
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
    package static let spacing: CGFloat = 24

    /// The space.
    package var body: some View {
        Color.clear.frame(width: 0, height: Self.spacing).accessibilityHidden(true)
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
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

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
        Text(text).font(Font(font)).foregroundStyle(Color(nsColor: FabricColor.color(colour, contrast: contrast))).lineSpacing(extra)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Settings choice placement, including inline sheet and dependent rows.
package typealias PrefsCheckboxPlacement = ChoiceRowPlacement

/// Whether the parent checkbox allows changing the dependent choices.
package typealias PrefsParentState = ChoiceRowParentState

/// Supplies the native choice mark, typography, title activation and help to the C69 layout.
struct PrefsChoiceLine: View {
    /// Checkbox or radio.
    private let kind: PrefsChoiceKind
    /// The title.
    private let title: String
    /// The help line.
    private let help: String?
    /// The native mark's value.
    private let isOn: Bool
    /// The title's colour.
    private let titleColour: PaintRole
    /// The help line's colour.
    private let helpColour: PaintRole
    /// The row's place and availability.
    private let placement: PrefsCheckboxPlacement
    /// The action shared by the mark and title.
    private let press: () -> Void

    /// A choice rendered with the app's mark and typography.
    init(
        kind: PrefsChoiceKind, title: String, help: String?, isOn: Bool, titleColour: PaintRole, helpColour: PaintRole,
        placement: PrefsCheckboxPlacement = .inline, press: @escaping () -> Void
    ) {
        self.kind = kind
        self.title = title
        self.help = help
        self.isOn = isOn
        self.titleColour = titleColour
        self.helpColour = helpColour
        self.placement = placement
        self.press = press
    }

    /// The native mark, active label and optional help.
    var body: some View {
        ChoiceRowLayout(
            markSide: PrefsChoiceMark.side, markGap: PrefsChoiceMark.gap, markTop: PrefsChoiceMark.top, placement: placement,
            help: help.map { PrefsText($0, role: .prefsDescription, colour: helpColour) }
        ) {
            PrefsChoiceButton(kind: kind, title: title, isOn: isOn, press: press)
        } label: {
            PrefsChoiceTitle(title: title, colour: titleColour, press: press)
        }
    }
}

/// Activates the native mark's action from its visible label while VoiceOver reads the native button.
private struct PrefsChoiceTitle: View {
    /// The visible label.
    let title: String
    /// The label's paint.
    let colour: PaintRole
    /// Activates the native choice.
    let press: () -> Void
    /// Whether this choice is available in the current row.
    @Environment(\.isEnabled) private var isEnabled

    /// The label, including its full text line's inset within the tap region.
    var body: some View {
        PrefsText(title, role: .prefsBody, colour: colour).padding(.vertical, ChoiceRowMetrics.lineInset)
            .contentShape(Rectangle()).onTapGesture { if isEnabled { press() } }.prefsPointer().accessibilityHidden(true)
    }
}

/// A checkbox row (C69): Slack's 13 pt checkbox (`PrefsChoiceMark`), its title 13 pt after it in 15/22 `prefsBody`,
/// help under the title in 15/22 `metaText` indented to it, rows 26 pt apart as Slack's (`preferences/003`:
/// each 22 pt line and 4 pt under the row); a dependent row is indented 24 pt, as Slack's nested options are
/// (`preferences/045`), and disabled while its parent is off, its mark dimmed and its title and help in the system's
/// disabled ink.
package struct PrefsCheckboxRow: View {
    /// The title.
    let title: String
    /// The help line.
    let help: String?
    /// The value.
    @Binding var isOn: Bool
    /// Where the row sits.
    let placement: PrefsCheckboxPlacement
    /// Whether an enclosing view disabled the row.
    @Environment(\.isEnabled) private var environmentEnabled

    /// A checkbox row.
    package init(_ title: String, help: String? = nil, isOn: Binding<Bool>, placement: PrefsCheckboxPlacement = .topLevel) {
        self.title = title
        self.help = help
        _isOn = isOn
        self.placement = placement
    }

    /// The leading indent of this row.
    package var indent: CGFloat { placement.indent }

    /// Whether the placement allows changes.
    package var placementAllowsChanges: Bool { placement.allowsChanges }

    /// The title's colour role when the row is `enabled`.
    package static func titleColour(enabled: Bool) -> PaintRole {
        enabled ? .fixed(.bodyText) : .fixed(.disabledGlyph)
    }

    /// The help line's colour role when the row is `enabled`.
    package static func helpColour(enabled: Bool) -> PaintRole {
        enabled ? .fixed(.metaText) : .fixed(.disabledGlyph)
    }

    /// The distance between adjacent one-line choices.
    package static var pitch: CGFloat { ChoiceRowMetrics.pitch }

    /// The row.
    package var body: some View {
        let enabled = environmentEnabled && placementAllowsChanges
        PrefsChoiceLine(
            kind: .checkbox, title: title, help: help, isOn: isOn, titleColour: Self.titleColour(enabled: enabled),
            helpColour: Self.helpColour(enabled: enabled), placement: placement
        ) { isOn.toggle() }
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
    /// The enclosing control size, used where the row supplies its own label.
    @Environment(\.controlSize) private var controlSize

    /// Space from a row label to the select (C69).
    private static let labelGap: CGFloat = 6
    /// Space from the select to the help line (C69).
    private static let helpGap: CGFloat = 4
    /// Space below the row (C69).
    private static let bottomInset: CGFloat = 10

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
        VStack(alignment: .leading, spacing: 0) {
            if showsLabel {
                PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            }
            PopUpButton(items: items, selection: $selection)
                .controlSize(showsLabel ? controlSize : .large)
                .frame(minWidth: PrefsSelectButton.minimumWidth, maxWidth: PreferencesRows.measure, alignment: .leading)
                .fixedSize().padding(.top, showsLabel ? Self.labelGap : 0).accessibilityLabel(label)
            if let help {
                PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, Self.helpGap)
            }
        }
        .padding(.bottom, Self.bottomInset)
    }
}

/// The section-title initializer of `PrefsPopUpRow` used by Camera and Text Size.
typealias SectionPopUpRow = PrefsPopUpRow

/// Slack's select (`PrefsSelectButton`) in SwiftUI.
struct PopUpButton: NSViewRepresentable {
    /// The items.
    let items: [String]
    /// The chosen item.
    @Binding var selection: Int

    /// The select.
    func makeNSView(context: Context) -> PrefsSelectButton {
        let button = PrefsSelectButton()
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        return button
    }

    /// Updates the items, the selection and the contrast.
    func updateNSView(_ button: PrefsSelectButton, context: Context) {
        button.contrast = context.environment.fabricContrast
        if button.itemTitles != items {
            button.removeAllItems()
            button.addItems(withTitles: items)
            button.invalidateIntrinsicContentSize()
        }
        button.selectItem(at: selection)
        button.needsDisplay = true
        context.coordinator.selection = $selection
    }

    /// As wide as the widest item with the insets and chevron, at least 240 pt and at most the measure; 36 pt tall.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PrefsSelectButton, context: Context) -> CGSize? {
        CGSize(width: Self.width(fitting: nsView.intrinsicContentSize.width), height: PrefsSelectButton.height)
    }

    /// The select's width for an intrinsic width of `intrinsic`.
    static func width(fitting intrinsic: CGFloat) -> CGFloat {
        min(PreferencesRows.measure, max(PrefsSelectButton.minimumWidth, intrinsic))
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

/// A status line (C69): one sentence in `prefsDescription` ending with a period, with at most one push button, which
/// sits on its own line 12 pt under the sentence as Slack's Preferences buttons do (`preferences/012`'s Set Email
/// Notifications, `045`'s Get a Forwarding Address).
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

    /// The gap between the sentence and the button under it.
    package static let buttonGap: CGFloat = 12

    /// The line.
    package var body: some View {
        VStack(alignment: .leading, spacing: Self.buttonGap) { content }
    }

    /// The sentence and the button.
    @ViewBuilder private var content: some View {
        PrefsText(sentence, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        if let button {
            Button(button.title, action: button.action).buttonStyle(PrefsButtonStyle()).firstClick(button.reach).accessibilityLabel(button.title)
        }
    }
}

/// A push button of a row: its title and action.
package struct PrefsButton {
    /// The title.
    let title: String
    /// The action.
    let action: () -> Void
    /// Whom the action reaches: a button whose action others see at once refuses the first click from another app
    /// (`FirstClick.swift`).
    let reach: FirstClickReach

    /// A button.
    package init(_ title: String, reach: FirstClickReach = .onlyHere, action: @escaping () -> Void) {
        self.title = title
        self.reach = reach
        self.action = action
    }
}

/// A list card's remove buttons (C69): each row ends with an always-visible `xmark` at 13 pt in `metaText` on a 24 pt
/// target, its tooltip and label naming the action for that row ("Unblock Ben Ortiz").
package struct PrefsRowRemoval {
    /// The tooltip and accessibility label for a row's remove button.
    let label: (String) -> String
    /// Removes the row.
    let action: (String) -> Void

    /// Remove buttons labelled by `label`, doing `action`.
    package init(label: @escaping (String) -> String, action: @escaping (String) -> Void) {
        self.label = label
        self.action = action
    }
}

/// A list card (C69): a bordered list as wide as the measure on `cardBackground`, a 1 pt `hairline` edge, radius 12,
/// rows separated by hairlines; a row may end with an always-visible remove button, and the add button sits 8 pt
/// under the card at the leading edge; empty, Slack's empty-state well instead (`PrefsEmptyWell`, `preferences/057`).
package struct PrefsListCard<Row: View>: View {
    /// The rows' titles, in order.
    let rows: [String]
    /// The empty line.
    let empty: String
    /// The rows' remove buttons, when rows can be removed.
    let removal: PrefsRowRemoval?
    /// The add button under the card, when rows can be added.
    let add: PrefsButton?
    /// One row's view.
    let row: (String) -> Row
    /// Where the hairline between rows starts, from the card's leading edge: at the rows' text.
    let dividerInset: CGFloat
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A list card; `dividerInset` puts the hairline between rows under the rows' text when they lead with a tile
    /// (the Devices card's 28 pt tile and 10 pt gap: 50 pt), as Slack's lists start it at the text.
    package init(
        rows: [String], empty: String, removal: PrefsRowRemoval? = nil, add: PrefsButton? = nil, dividerInset: CGFloat = Self.rowInset,
        @ViewBuilder row: @escaping (String) -> Row
    ) {
        self.rows = rows
        self.empty = empty
        self.removal = removal
        self.add = add
        self.dividerInset = dividerInset
        self.row = row
    }

    /// The rows' leading inset in the card.
    package static var rowInset: CGFloat {
        12
    }

    /// The remove button's target side (C69).
    package static var removeTarget: CGFloat {
        24
    }

    /// The gap between the card and the add button (C69).
    package static var addGap: CGFloat {
        8
    }

    /// The remove glyph (C69: `xmark` at 13 pt).
    package static var removeSymbol: SymbolUse {
        SymbolUse(.xmark, 13)
    }

    /// The card, then the add button.
    package var body: some View {
        VStack(alignment: .leading, spacing: Self.addGap) {
            card
            if let add {
                Button(add.title, action: add.action).buttonStyle(PrefsButtonStyle()).firstClick(add.reach).accessibilityLabel(add.title)
            }
        }
        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
    }

    /// The bordered list.
    private var card: some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                PrefsEmptyWell(empty)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 8) {
                        row(title).frame(maxWidth: .infinity, alignment: .leading)
                        if let removal {
                            removeButton(for: title, removal: removal)
                        }
                    }
                    .padding(.leading, Self.rowInset).padding(.trailing, removal == nil ? 12 : 6)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    if index < rows.count - 1 {
                        Rectangle().fill(colour(.hairline)).frame(height: 1).padding(.leading, dividerInset)
                    }
                }
            }
        }
        .frame(maxWidth: PreferencesRows.measure)
        .background(rows.isEmpty ? Color.clear : colour(.cardBackground))
        .clipShape(RoundedRectangle(cornerRadius: rows.isEmpty ? PrefsEmptyWell.radius : FabricMetric[.bannerRadius], style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FabricMetric[.bannerRadius], style: .continuous).strokeBorder(rows.isEmpty ? Color.clear : colour(.hairline), lineWidth: 1))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }

    /// A row's remove button: the glyph centred on its 24 pt target, always visible, on a plate while the pointer is over
    /// it (`PrefsPlainButtonStyle`).
    private func removeButton(for title: String, removal: PrefsRowRemoval) -> some View {
        let label = removal.label(title)
        return Button { removal.action(title) } label: {
            Image(nsImage: FabricSymbol.image(Self.removeSymbol) ?? NSImage()).renderingMode(.template)
                .foregroundStyle(colour(.metaText))
                .frame(width: Self.removeTarget, height: Self.removeTarget).contentShape(Rectangle())
        }
        .buttonStyle(PrefsPlainButtonStyle()).help(label).accessibilityLabel(label)
    }
}

/// A quiet link (C69): `link` text with no border and the link role, as Slack's Edit and Learn more links (#1264A3),
/// in `prefsBody`. It is the window's shared link (`ContentLinkButton`): underlined while the pointer is over it where a
/// click reaches it and while it is pressed, the pointing hand there, and it acts on the first click while the Settings
/// window is not the active one (DESIGN 3.22.2, C41; the lead's rules of 2026-11-13). Disabled, it is plain and takes no
/// hover; VoiceOver reads it as a link named by its title.
package struct PrefsQuietLink: NSViewRepresentable {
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
    package func makeNSView(context: Context) -> ContentLinkButton {
        let link = ContentLinkButton(title: title, font: FabricFont.font(.prefsBody))
        link.target = context.coordinator
        link.action = #selector(Coordinator.followed(_:))
        return link
    }

    /// Follows the title, the action, the contrast and whether the link can be followed.
    package func updateNSView(_ link: ContentLinkButton, context: Context) {
        context.coordinator.action = action
        if link.title != title {
            link.title = title
        }
        link.setVoiceOverLabel(title)
        link.contrast = context.environment.fabricContrast
        link.isEnabled = context.environment.isEnabled
    }

    /// The title's size.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView link: ContentLinkButton, context: Context) -> CGSize? {
        link.intrinsicContentSize
    }

    /// The coordinator that runs the action.
    package func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    /// Runs the link's action.
    @MainActor
    package final class Coordinator: NSObject {
        /// The action.
        var action: () -> Void

        /// A coordinator running `action`.
        init(action: @escaping () -> Void) {
            self.action = action
        }

        /// The link was followed.
        @objc func followed(_ sender: Any?) {
            action()
        }
    }
}

/// Key caps inside help text (C69): 12 pt text on a radius-4 rectangle of `reactionFill` with a 1 pt `hairline`.
package struct PrefsKeyCap: View {
    /// The key's name.
    let key: String
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A key cap.
    package init(_ key: String) {
        self.key = key
    }

    /// The cap.
    package var body: some View {
        Text(key).font(Font(FabricFont.font(size: 12, weight: .regular, design: .standard)))
            .foregroundStyle(colour(.bodyText)).padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(colour(.reactionFill)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(colour(.hairline), lineWidth: 1))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// Slack's empty-state well (C69, `preferences/057`'s "You haven't blocked any invitations…"): 48 pt tall on
/// `prefsEmptyFill`, radius 8, an 18 pt `info.circle` 18 pt in, then the sentence 13 pt after it in 15/22 `prefsBody`,
/// left-aligned.
package struct PrefsEmptyWell: View {
    /// The sentence.
    let sentence: String
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A well saying `sentence`.
    package init(_ sentence: String) {
        self.sentence = sentence
    }

    /// The well's minimum height.
    package static let height: CGFloat = 48
    /// The well's corner radius.
    package static let radius: CGFloat = 8
    /// The glyph.
    package static let symbol = SymbolUse(.infoCircle, 18)

    /// The well.
    package var body: some View {
        HStack(spacing: 13) {
            Image(nsImage: FabricSymbol.image(Self.symbol) ?? NSImage()).renderingMode(.template)
                .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.bodyText), contrast: contrast))).accessibilityHidden(true)
            PrefsText(sentence, role: .prefsBody, colour: .fixed(.bodyText))
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(Color(nsColor: FabricColor.color(.fixed(.prefsEmptyFill), contrast: contrast))))
    }
}
