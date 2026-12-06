package import AppKit
internal import FabricComponents
package import SwiftUI

/// One choice of a radio group (C69): its title in `prefsBody` and an optional help line under it.
package struct PrefsRadioOption: Hashable, Sendable {
    /// The title.
    package let title: String
    /// The help line, indented to the title.
    package let help: String?

    /// A choice titled `title`.
    package init(_ title: String, help: String? = nil) {
        self.title = title
        self.help = help
    }
}

/// A radio group (C69): Slack's 13 pt radios (`PrefsChoiceMark`), titles in `prefsBody`, rows 26 pt apart as Slack's
/// (`preferences/040`: each 22 pt line and 4 pt under the row), each with an optional help line under its title in
/// 15/22 `metaText`, indented to it (`preferences/057`); the group's label is the section title or, given
/// here, a `prefsLabel` line 6 pt above the radios.
package struct PrefsRadioGroup: View {
    /// The label line, when the section title does not already name the group.
    let label: String?
    /// The choices, in order.
    let options: [PrefsRadioOption]
    /// The chosen option's index.
    @Binding var selection: Int
    /// Whether the group sits in a sheet, whose gaps replace the pane gap under it.
    @Environment(\.isInSheetBody) private var inSheet

    /// A group of `options`.
    package init(_ label: String? = nil, options: [PrefsRadioOption], selection: Binding<Int>) {
        self.label = label
        self.options = options
        _selection = selection
    }

    /// The gap between one radio's last line and the next radio (C69).
    package static let spacing: CGFloat = 4
    /// The help line's indent: the radio and the gap to its title.
    package static var helpIndent: CGFloat { PrefsChoiceMark.titleIndent }

    /// The group.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText)).padding(.bottom, 6)
            }
            VStack(alignment: .leading, spacing: Self.spacing) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    PrefsChoiceLine(
                        kind: .radio, title: option.title, help: option.help, isOn: selection == index, titleColour: .fixed(.bodyText),
                        helpColour: .fixed(.metaText)
                    ) { selection = index }
                }
            }
            .accessibilityElement(children: .contain)
        }
        .padding(.bottom, inSheet ? 0 : 10)
    }
}

/// A field row's text between commits (C69): the field commits on Return or when it loses focus, and reverts to the
/// stored value on Escape. A value type, so the rule is tested without a window.
nonisolated package struct PrefsFieldDraft: Sendable, Hashable {
    /// The value last committed or set from outside.
    package private(set) var stored: String
    /// What the field shows.
    package var text: String

    /// A draft showing `stored`.
    package init(stored: String) {
        self.stored = stored
        text = stored
    }

    /// Return or loss of focus: the shown text becomes the stored value. Answers the value to write, or nothing when
    /// the text is what was stored, so a field left unchanged writes nothing.
    package mutating func commit() -> String? {
        guard text != stored else {
            return nil
        }
        stored = text
        return text
    }

    /// Whether the shown text differs from the stored value: Save and Cancel show beside the field.
    package var isEdited: Bool {
        text != stored
    }

    /// What Save does with the shown text: nothing when it is the stored value, ask first when it is empty and an empty
    /// value removes something everyone sees (`asksWhenEmpty`), save it otherwise.
    package func saving(asksWhenEmpty: Bool) -> PrefsDraftSave {
        guard isEdited else {
            return .nothing
        }
        return text.isEmpty && asksWhenEmpty ? .ask : .save(text)
    }

    /// Escape: the field shows the stored value again.
    package mutating func revert() {
        text = stored
    }

    /// The stored value changed from outside (a failed write returns the row to it): the field shows it.
    package mutating func storedChanged(to value: String) {
        stored = value
        text = value
    }
}

/// What a field row's Save does with its draft.
nonisolated package enum PrefsDraftSave: Sendable, Equatable {
    /// The text is the stored value: nothing.
    case nothing
    /// Empty where emptying removes what everyone sees: ask first.
    case ask
    /// Write this text.
    case save(String)
}

/// The question a field row asks before it saves an empty text, and its confirming button.
package struct PrefsEmptyQuestion {
    /// The question ("Remove your display name? People will see your user ID instead.").
    let sentence: String
    /// The confirming button ("Remove").
    let confirm: String

    /// A question `sentence` confirmed by `confirm`.
    package init(_ sentence: String, confirm: String) {
        self.sentence = sentence
        self.confirm = confirm
    }
}

/// Save and Cancel beside a field whose text differs from the stored value (C69; DESIGN 3.24's typed text that others
/// see): Save writes it, Cancel puts the stored text back; leaving the field keeps both and the draft. Save writes what
/// everyone sees, so it refuses a click that only brings Fabric forward; Cancel takes it.
struct PrefsDraftButtons: View {
    /// Save.
    let save: () -> Void
    /// Cancel.
    let cancel: () -> Void

    /// The two buttons, Cancel first, the primary trailing.
    var body: some View {
        SettingsActionGroup {
            Button(PrefsDraftCopy.cancel, action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(PrefsDraftCopy.cancel)
            Button(PrefsDraftCopy.save, action: save).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .accessibilityLabel(PrefsDraftCopy.save)
        }
    }
}

/// The question under a field before an empty text is saved, with Cancel and the confirming button.
struct PrefsEmptyQuestionLine: View {
    /// The question.
    let question: PrefsEmptyQuestion
    /// The confirming button's action.
    let confirm: () -> Void
    /// Cancel's action.
    let cancel: () -> Void

    /// The sentence and the buttons. The form row separates this group from the field.
    var body: some View {
        SettingsConfirmationLine {
            PrefsText(question.sentence, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        } actions: {
            SettingsActionGroup {
                Button(PrefsDraftCopy.cancel, action: cancel).buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(PrefsDraftCopy.cancel)
                Button(question.confirm, action: confirm).buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                    .accessibilityLabel(question.confirm)
            }
        }
    }
}

/// The words of a field row's own buttons.
package enum PrefsDraftCopy {
    /// Writes the typed text.
    package static let save = "Save"
    /// Puts the stored text back.
    package static let cancel = "Cancel"
}

/// What shows under a field row's field (C69).
package struct PrefsFieldNotes {
    /// The help line in `prefsHelp`.
    let help: String?
    /// The entry error, in 13 pt `metaText` after an outline `exclamationmark.triangle`.
    let error: String?

    /// Notes with `help` and an entry `error`.
    package init(help: String? = nil, error: String? = nil) {
        self.help = help
        self.error = error
    }
}

/// A field row (C69): a `prefsLabel` line, 6 pt, a field in Slack's 36 pt input chrome (`PrefsFieldChrome`) as wide as
/// the measure or the width the row states, then an entry error and the help under it. Its text is what others see (a
/// display name), so it is saved only on Return or with Save, which appears beside the field with Cancel while the text
/// differs from the stored value; Cancel or Escape puts the stored text back, and leaving the field keeps the draft and
/// the two buttons (`PrefsFieldDraft`; DESIGN 3.24). With `emptyQuestion`, saving an empty text asks first.
package struct PrefsFieldRow: View {
    /// The label line, also the field's accessibility label.
    let label: String
    /// The field's width, at most the measure.
    let width: CGFloat
    /// The help and the entry error.
    let notes: PrefsFieldNotes
    /// The question before an empty text is saved, when emptying removes what everyone sees.
    let emptyQuestion: PrefsEmptyQuestion?
    /// The field's placeholder; the label when nil.
    let placeholder: String?
    /// The stored value, written on each save.
    @Binding var value: String
    /// The text between saves.
    @State private var draft: PrefsFieldDraft
    /// Whether the question before saving an empty text shows.
    @State private var asking = false
    /// Whether the field has focus, as the field says.
    @State private var focused = false
    /// The display options' contrast, for the error's glyph.
    @Environment(\.fabricContrast) private var contrast

    /// A row editing `value`, the field `width` wide (the measure when not given), asking `emptyQuestion` before an empty
    /// text is saved; `draft` starts it with typed text (renders and window tests).
    package init(
        _ label: String, value: Binding<String>, width: CGFloat = PreferencesRows.measure, notes: PrefsFieldNotes = PrefsFieldNotes(),
        emptyQuestion: PrefsEmptyQuestion? = nil, placeholder: String? = nil, draft: String? = nil
    ) {
        self.label = label
        self.placeholder = placeholder
        self.width = min(width, PreferencesRows.measure)
        self.notes = notes
        self.emptyQuestion = emptyQuestion
        _value = value
        var start = PrefsFieldDraft(stored: value.wrappedValue)
        if let draft {
            start.text = draft
        }
        _draft = State(initialValue: start)
    }

    /// The row.
    package var body: some View {
        LabeledFormRow(
            style: .field, label: PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText)),
            confirmation: asking ? emptyQuestion.map { PrefsEmptyQuestionLine(question: $0, confirm: write, cancel: { asking = false }) } : nil,
            validation: notes.error.map(errorLine),
            help: notes.help.map { PrefsText($0, role: .prefsHelp, colour: .fixed(.metaText)) }
        ) {
            HStack(spacing: PrefsButtonRow.spacing) {
                PrefsTextField(label: label, placeholder: placeholder ?? label, text: $draft.text, focused: $focused, submit: save, exit: cancel)
                    .prefsField(focused: focused)
                    .frame(maxWidth: .infinity)
                    .onChange(of: value) { _, newValue in
                        if newValue != draft.stored {
                            draft.storedChanged(to: newValue)
                            asking = false
                        }
                    }
                    .onChange(of: draft.text) { _, _ in asking = false }
                if draft.isEdited && !asking {
                    PrefsDraftButtons(save: save, cancel: cancel)
                }
            }
            .frame(maxWidth: width, alignment: .leading)
        }
    }

    /// The field's refusal treatment. Its icon stays out of the accessibility tree.
    private func errorLine(_ error: String) -> some View {
        InlineNoticeField(tint: Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast))) {
            PrefsText(error, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
    }

    /// Return or Save: writes the typed text, or asks first when it is empty and the row asks.
    private func save() {
        switch draft.saving(asksWhenEmpty: emptyQuestion != nil) {
        case .nothing: return
        case .ask: asking = true
        case .save: write()
        }
    }

    /// Writes the typed text.
    private func write() {
        asking = false
        if let committed = draft.commit() {
            value = committed
        }
    }

    /// Cancel or Escape: the stored text again.
    private func cancel() {
        asking = false
        draft.revert()
    }
}

/// A button row (C69): push buttons at `.large` (28 pt), natural width, 8 pt apart, never full width. Standalone, it
/// ends its Settings row with the row gap under it; inline, it sits under a status sentence with nothing added below.
package struct PrefsButtonRow: View {
    /// The buttons, leading first.
    let buttons: [PrefsButton]
    /// Whether the row is its Settings row's last content, which keeps the row gap under it.
    let standalone: Bool

    /// A row of `buttons`, standalone unless it sits inside another row's content.
    package init(_ buttons: [PrefsButton], standalone: Bool = true) {
        self.buttons = buttons
        self.standalone = standalone
    }

    /// The gap between buttons (C69).
    package static let spacing = SettingsControlRowMetrics.actionGap

    /// The row.
    package var body: some View {
        SettingsActionGroup(standalone: standalone) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                Button(button.title, action: button.action).buttonStyle(PrefsButtonStyle()).firstClick(button.reach).fixedSize().accessibilityLabel(button.title)
            }
        }
    }
}

/// Which of Slack's buttons a `PrefsButtonStyle` draws.
nonisolated package enum PrefsButtonKind: Sendable, Hashable {
    /// The bordered button: a 1 pt `listButtonEdge` on `cardBackground`, the title in `listButtonText`.
    case standard
    /// The primary button of a sheet: `primaryGreen` with an `onPrimary` title, no edge (Slack's Save and Next).
    case primary
    /// A destructive confirmation: `destructiveFill` with an `onPrimary` title, no edge (Slack's Delete).
    case destructive
}

/// Slack's button (`preferences/045`'s Get a Forwarding Address, its dialogs' footers): 36 pt tall, 12 pt padding,
/// radius 8, the title in 15 pt Bold; bordered (`standard`), green (`primary`) or red (`destructive`). While the pointer
/// is over it the bordered button fills `rowHover` and the filled ones darken a step, and while it is pressed they go
/// one step further (`ContentButtonLook`, the window's content buttons' rules, DESIGN C67 and the lead's decision of
/// 2026-11-13), with the pointing hand over it (`PrefsPointer`); disabled, the primary is Slack's `primaryDisabledFill`
/// under a `primaryDisabledText` title, the others dim, and none reacts to the pointer. Content, never glass.
package struct PrefsButtonStyle: ButtonStyle {
    /// The button's height.
    package static let height = SettingsButtonGeometry.textHeight
    /// The title's padding at each side.
    package static let padding = SettingsButtonGeometry.textPadding
    /// The corner radius.
    package static let radius = SettingsButtonGeometry.text.radius
    /// The kind.
    let kind: PrefsButtonKind
    /// The least width: 0, or a question's footer button's 80 pt (`dialog`).
    let minimumWidth: CGFloat
    /// Whether the button can be pressed.
    @Environment(\.isEnabled) private var isEnabled

    /// The style of `kind`, at least `minimumWidth` wide.
    package init(_ kind: PrefsButtonKind = .standard, minimumWidth: CGFloat = 0) {
        self.kind = kind
        self.minimumWidth = minimumWidth
    }

    /// The style of a question's footer button of `kind`: as wide as the app's questions draw theirs (`FormKit.dialogButton`,
    /// at least 80 pt), so two sheets that ask about the same thing put their buttons alike (B-78).
    package static func dialog(_ kind: PrefsButtonKind = .standard) -> PrefsButtonStyle {
        PrefsButtonStyle(kind, minimumWidth: FormKit.dialogButtonMinimumWidth)
    }

    /// The button: its face in the state the pointer and the mouse put it in.
    package func makeBody(configuration: Configuration) -> some View {
        PrefsStatefulButton(configuration: configuration) { state, contrast in
            Self.face(configuration.label, kind: kind, state: state, enabled: isEnabled, contrast: contrast, minimumWidth: minimumWidth)
        }
    }

    /// What a button of `kind` titled `label` draws in `state`, at least `minimumWidth` wide.
    static func face<Label: View>(
        _ label: Label, kind: PrefsButtonKind, state: ContentButtonState, enabled: Bool, contrast: ContrastSetting, minimumWidth: CGFloat = 0
    ) -> some View {
        let geometry = SettingsButtonGeometry.text
        let disabledPrimary = !enabled && kind == .primary
        return label
            .font(Font(FabricFont.font(.prefsSectionTitle)))
            .foregroundStyle(colour(disabledPrimary ? .primaryDisabledText : kind == .standard ? .listButtonText : .onPrimary, contrast: contrast))
            .lineLimit(1)
            .padding(.horizontal, padding)
            .frame(minWidth: minimumWidth)
            .frame(height: height)
            .background(
                ButtonBackground(
                    geometry: geometry,
                    fill: fill(of: kind, in: .rest, enabled: enabled, contrast: contrast),
                    overlay: fill(of: kind, in: state, enabled: enabled, contrast: contrast),
                    outline: kind == .standard ? FabricColor.color(.fixed(.listButtonEdge), contrast: contrast) : nil,
                    outlineWidth: SettingsButtonGeometry.outlineWidth))
            .contentShape(geometry.hitShape)
            .opacity(enabled || disabledPrimary ? 1 : 0.5)
    }

    /// The fill of `kind` in `state`: the content button of the same look's (`ContentButtonLook`), and a disabled primary
    /// Slack's `primaryDisabledFill`. Resolves in the appearance it draws in. A face lays it over the rest fill, so the
    /// bordered button's translucent `rowHover` greys its `cardBackground` rather than letting the pane show through.
    package static func fill(of kind: PrefsButtonKind, in state: ContentButtonState, enabled: Bool, contrast: ContrastSetting) -> NSColor {
        switch kind {
        case .primary where !enabled: FabricColor.color(.fixed(.primaryDisabledFill), contrast: contrast)
        case .standard: PrefsButtonLook.colour(of: .outlined, in: enabled ? state : .rest, contrast: contrast)
        case .primary: PrefsButtonLook.colour(of: .green, in: state, contrast: contrast)
        case .destructive: PrefsButtonLook.colour(of: .destructive, in: enabled ? state : .rest, contrast: contrast)
        }
    }

    /// `role` in `contrast`.
    private static func colour(_ role: ColourRole, contrast: ContrastSetting) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// The text size row (C69, 3.24.9, [D36]): Slack's select (`PrefsSelectButton`, as Slack's Appearance draws its Font
/// choice, `preferences/027`) over `TranscriptScale`'s seven steps, each named by its body size ("15 pt (default)"),
/// with no line of its own since the section title names it; Slack draws all of its preference controls and has no
/// system slider. VoiceOver reads the label and the chosen step.
package struct PrefsTextSizeRow: View {
    /// The select's accessibility label ("Text size").
    let label: String
    /// The chosen step.
    @Binding var scale: TranscriptScale
    /// A step's name in the select.
    let itemTitle: (TranscriptScale) -> String

    /// A select for `scale`, labelled `label`, naming each step with `itemTitle`.
    package init(_ label: String, scale: Binding<TranscriptScale>, itemTitle: @escaping (TranscriptScale) -> String) {
        self.label = label
        _scale = scale
        self.itemTitle = itemTitle
    }

    /// The row.
    package var body: some View {
        SectionPopUpRow(
            label: label, items: TranscriptScale.allCases.map(itemTitle),
            selection: Binding(
                get: { scale.rawValue },
                set: { step in
                    if let chosen = TranscriptScale(rawValue: step) {
                        scale = chosen
                    }
                }),
            help: nil)
    }
}

/// A banner row (C69): a [C37] banner as wide as the measure at the top of the section it concerns, one sentence and at
/// most one button, content and never glass (3.24).
package struct PrefsBannerRow: View {
    /// The kind.
    let kind: BannerKind
    /// The words.
    let text: BannerText
    /// The one button, when the banner has one.
    let action: StateAction?

    /// A banner of `kind` saying `text`, with at most one button.
    package init(kind: BannerKind, text: BannerText, action: StateAction? = nil) {
        self.kind = kind
        self.text = text
        self.action = action
    }

    /// The native banner wraps at the current section width and reserves its fitted height.
    package var body: some View {
        SettingsBannerPlacement {
            PrefsBanner(kind: kind, text: text, action: action)
        }
    }
}

/// C37's `BannerCardView` in SwiftUI, made in the environment's colour scheme and contrast.
struct PrefsBanner: NSViewRepresentable {
    /// The kind.
    let kind: BannerKind
    /// The words.
    let text: BannerText
    /// The one button.
    let action: StateAction?

    /// The banner card.
    func makeNSView(context: Context) -> BannerCardView {
        make(colorScheme: context.environment.colorScheme, contrast: context.environment.fabricContrast)
    }

    /// Nothing changes after the banner is made: a new banner is a new row.
    func updateNSView(_ banner: BannerCardView, context: Context) {}

    /// Fitting mutates an AppKit card's layout. Measure a detached card so a width probe cannot move the visible one.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BannerCardView, context: Context) -> CGSize? {
        let measure = PreferencesRows.measure
        let width = min(measure, max(0, proposal.width ?? measure))
        guard width > 0 else { return .zero }
        let card = make(colorScheme: context.environment.colorScheme, contrast: context.environment.fabricContrast)
        return CGSize(width: width, height: card.height(forWidth: width))
    }

    /// A banner card in `colorScheme` and `contrast`. The row measures its height on one of its own, detached, since
    /// measuring lays the card out, which the hosted card must not do inside SwiftUI's sizing pass.
    func make(colorScheme: ColorScheme, contrast: ContrastSetting) -> BannerCardView {
        let appearance: DesignAppearance = colorScheme == .dark ? .dark : .light
        return BannerCardView(kind: kind, text: text, actions: [action].compactMap { $0 }, close: nil, contrast: contrast, appearance: appearance, settings: true)
    }
}

extension PrefsExampleCard where Accessory == EmptyView {
    /// A card captioned `caption` around `content`, with nothing over its edge.
    package init(_ caption: String, @ViewBuilder content: () -> Content) {
        self.init(caption, content: content) { EmptyView() }
    }
}

/// An example card (C69, 3.24): "Here's an example:" in `prefsCaption`, then a card with Slack's tight corners on
/// `cardBackground` with a 1 pt `hairline` edge and 12 pt padding, drawing real components at the setting's value.
package struct PrefsExampleCard<Content: View, Accessory: View>: View {
    /// The caption ("Here's an example:").
    let caption: String
    /// The components the card draws.
    let content: Content
    /// What sits over the card's top trailing edge.
    let accessory: Accessory
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A card captioned `caption` around `content`.
    package init(_ caption: String, @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.caption = caption
        self.content = content()
        self.accessory = accessory()
    }

    /// The card's corner radius (C69).
    package static var radius: CGFloat {
        SettingsExampleCardMetrics.exampleRadius
    }

    /// The card's padding (C69).
    package static var padding: CGFloat {
        SettingsExampleCardMetrics.padding
    }

    /// The caption and the card.
    package var body: some View {
        SettingsExampleCard(maximumWidth: PreferencesRows.measure, fill: colour(.cardBackground), border: colour(.hairline)) {
            PrefsText(caption, role: .prefsCaption, colour: .fixed(.metaText))
        } content: {
            content
        } accessory: {
            accessory
        }
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
