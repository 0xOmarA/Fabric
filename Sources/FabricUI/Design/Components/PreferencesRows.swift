package import AppKit
package import FabricComponents
package import SwiftUI

/// The display options' contrast the rows draw Fabric's own colours in.
extension EnvironmentValues {
    /// Under Increase Contrast every custom role of the rows takes its increased-contrast value (2.9.9): the list
    /// card's, example card's and key cap's edges and the section hairline the increased-contrast `hairline` (3.24).
    /// A Settings window under the system's setting already resolves in a high-contrast appearance; offscreen no
    /// appearance reports it, so the render harness sets this from its display options.
    @Entry package var fabricContrast: ContrastSetting = .standard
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
        FormReadingText(
            text, font: FabricFont.font(role), lineHeight: role.style.lineHeight(),
            ink: Color(nsColor: FabricColor.color(colour, contrast: contrast)))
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
    /// Whether the value is not known: the checkbox shows the mixed state.
    private let isMixed: Bool
    /// The symbol drawn before the title, in the help line's colour, when the title needs its kind shown.
    private let titleSymbol: SymbolName?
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
        kind: PrefsChoiceKind, title: String, help: String?, isOn: Bool, isMixed: Bool = false, titleSymbol: SymbolName? = nil,
        titleColour: PaintRole, helpColour: PaintRole, placement: PrefsCheckboxPlacement = .inline, press: @escaping () -> Void
    ) {
        self.titleSymbol = titleSymbol
        self.kind = kind
        self.title = title
        self.help = help
        self.isOn = isOn
        self.isMixed = isMixed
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
            PrefsChoiceButton(kind: kind, title: title, isOn: isOn, isMixed: isMixed, press: press)
        } label: {
            PrefsChoiceTitle(title: title, colour: titleColour, symbol: titleSymbol.map { ($0, helpColour) }, press: press)
        }
    }
}

/// Activates the native mark's action from its visible label while VoiceOver reads the native button.
private struct PrefsChoiceTitle: View {
    /// The visible label.
    let title: String
    /// The label's paint.
    let colour: PaintRole
    /// The symbol before the label and its paint, if any.
    let symbol: (name: SymbolName, colour: PaintRole)?
    /// Activates the native choice.
    let press: () -> Void
    /// Forwards the available native mark's action from the label.
    var body: some View {
        ChoiceRowTitle(press: press) {
            HStack(spacing: SettingsRowGlyphMetrics.gap) {
                if let symbol {
                    // One slot for every kind's symbol, as the card's plain rows keep it (V1N-5).
                    PrefsKindSymbol(symbol.name, colour: symbol.colour).frame(width: SettingsRowGlyphMetrics.slot)
                }
                PrefsText(title, role: .prefsLabel, colour: colour).lineLimit(nil)
            }
        }
        .prefsPointer()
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

/// A Settings status with one optional action, placed by the shared form row.
package struct PrefsStatusLine: View {
    /// The current status sentence.
    let sentence: String
    /// The button's title and action, if the status offers one.
    let button: PrefsButton?
    /// The caller's measured placement for the action.
    let placement: FormStatusActionPlacement

    /// Supplies the status and optional action to the form row.
    package init(_ sentence: String, button: PrefsButton? = nil, placement: FormStatusActionPlacement = .below) {
        self.sentence = sentence
        self.button = button
        self.placement = placement
    }

    /// The gap shared by stacked actions.
    package static var buttonGap: CGFloat { FormStatusAction<Text, EmptyView>.gap }

    /// Supplies the selected semantic typography and the button's existing first-click policy.
    package var body: some View {
        FormStatusAction(placement: placement, action: button.map(action)) {
            PrefsText(sentence, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// Builds the same native-style action used throughout Settings.
    private func action(_ button: PrefsButton) -> some View {
        Button(button.title, action: button.action).buttonStyle(PrefsButtonStyle()).firstClick(button.reach).accessibilityLabel(button.title)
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
    /// A visible action title where a generic remove mark would be ambiguous.
    let title: String?
    /// The tooltip and accessibility label for a row's remove button.
    let label: (String) -> String
    /// Removes the row.
    let action: (String) -> Void

    /// Remove buttons labelled by `label`, doing `action`.
    package init(title: String? = nil, label: @escaping (String) -> String, action: @escaping (String) -> Void) {
        self.title = title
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
    package static var rowInset: CGFloat { SettingsListCardMetrics.rowInset }

    /// The remove button's target side (C69).
    package static var removeTarget: CGFloat { SettingsListCardMetrics.removeTarget }

    /// The gap between the card and the add button (C69).
    package static var addGap: CGFloat { SettingsListCardMetrics.addGap }

    /// The remove glyph (C69: `xmark` at 13 pt).
    package static var removeSymbol: SymbolUse {
        SymbolUse(.xmark, SettingsListCardMetrics.removeGlyph)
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
        SettingsListCard(
            rows: rows, dividerInset: dividerInset, radius: FabricMetric[.bannerRadius],
            colours: (colour(.cardBackground), colour(.hairline)), placeholder: PrefsEmptyWell(empty),
            row: row, remove: removal.map { removal in { title in removeButton(for: title, removal: removal) } })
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
            if let title = removal.title {
                PrefsText(title, role: .prefsBody, colour: .fixed(.bodyText)).fixedSize()
            } else {
                SettingsListRemoveMark(image: FabricSymbol.image(Self.removeSymbol), ink: colour(.metaText))
            }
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
        FormShortcutKey(
            key, font: FabricFont.font(size: FormShortcutKey.fontSize, weight: .regular, design: .standard),
            colours: (colour(.bodyText), colour(.reactionFill), colour(.hairline)))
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
    package static let height = SettingsListCardMetrics.emptyHeight
    /// The well's corner radius.
    package static let radius = SettingsListCardMetrics.emptyRadius
    /// The glyph.
    package static let symbol = SymbolUse(.infoCircle, SettingsListCardMetrics.emptyMark)

    /// The well.
    package var body: some View {
        SettingsEmptyList(
            mark: FabricSymbol.image(Self.symbol),
            ink: Color(nsColor: FabricColor.color(.fixed(.bodyText), contrast: contrast)),
            fill: Color(nsColor: FabricColor.color(.fixed(.prefsEmptyFill), contrast: contrast))
        ) {
            PrefsText(sentence, role: .prefsBody, colour: .fixed(.bodyText))
        }
    }
}

/// A 13 pt symbol that names what a row holds (an email address's envelope, a phone number's phone), in `colour`.
/// VoiceOver skips it: the row says the kind in its label.
struct PrefsKindSymbol: View {
    /// The symbol's point size, the size of the row's 15 pt text's capitals.
    static let size = SettingsRowGlyphMetrics.size
    /// The symbol.
    let name: SymbolName
    /// Its paint.
    let colour: PaintRole
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The symbol `name` in `colour`.
    init(_ name: SymbolName, colour: PaintRole) {
        self.name = name
        self.colour = colour
    }

    /// The template symbol in the resolved paint.
    var body: some View {
        Image(nsImage: FabricSymbol.image(SymbolUse(name, Self.size)) ?? NSImage())
            .renderingMode(.template)
            .foregroundStyle(Color(nsColor: FabricColor.color(colour, contrast: contrast)))
            .accessibilityHidden(true)
    }
}
