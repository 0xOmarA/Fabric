package import AppKit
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

/// A radio group (C69): `NSButton` radios at regular size, titles in `prefsBody`, 8 pt apart, each with an optional help
/// line 2 pt under its title, indented to it; the group's label is the section title or, given here, a `prefsLabel`
/// line 6 pt above the radios.
package struct PrefsRadioGroup: View {
    /// The label line, when the section title does not already name the group.
    let label: String?
    /// The choices, in order.
    let options: [PrefsRadioOption]
    /// The chosen option's index.
    @Binding var selection: Int

    /// A group of `options`.
    package init(_ label: String? = nil, options: [PrefsRadioOption], selection: Binding<Int>) {
        self.label = label
        self.options = options
        _selection = selection
    }

    /// The gap between radios (C69).
    package static let spacing: CGFloat = 8
    /// The help line's indent: a regular radio's button and the gap to its title.
    package static let helpIndent: CGFloat = 20

    /// The group.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText)).padding(.bottom, 6)
            }
            VStack(alignment: .leading, spacing: Self.spacing) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                    VStack(alignment: .leading, spacing: 2) {
                        RadioButton(title: option.title, isOn: selection == index) { selection = index }.fixedSize()
                        if let help = option.help {
                            PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.leading, Self.helpIndent)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
        .padding(.bottom, 10)
    }
}

/// An `NSButton` radio at regular size whose title is Fabric's `prefsBody` in `bodyText`, in SwiftUI.
struct RadioButton: NSViewRepresentable {
    /// The title.
    let title: String
    /// Whether this radio is the chosen one.
    let isOn: Bool
    /// Chooses this radio.
    let choose: () -> Void

    /// The radio.
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(radioButtonWithTitle: title, target: context.coordinator, action: #selector(Coordinator.chosen(_:)))
        button.controlSize = .regular
        return button
    }

    /// Updates the title in the environment's contrast and the state.
    func updateNSView(_ button: NSButton, context: Context) {
        var attributes = FabricFont.attributes(.prefsBody)
        attributes[.foregroundColor] = FabricColor.color(.fixed(.bodyText), contrast: context.environment.fabricContrast)
        button.attributedTitle = NSAttributedString(string: title, attributes: attributes)
        button.state = isOn ? .on : .off
        context.coordinator.choose = choose
    }

    /// The coordinator that reports the choice.
    func makeCoordinator() -> Coordinator {
        Coordinator(choose: choose)
    }

    /// Reports the person's choice.
    @MainActor
    final class Coordinator: NSObject {
        /// Chooses the radio.
        var choose: () -> Void

        /// A coordinator running `choose`.
        init(choose: @escaping () -> Void) {
            self.choose = choose
        }

        /// The person clicked the radio.
        @objc func chosen(_ sender: NSButton) {
            choose()
        }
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

/// A field row (C69): a `prefsLabel` line, 6 pt, an `NSTextField` at `.large` (28 pt) as wide as the measure or the
/// width the row states, then an entry error and the help under it. It commits on Return or when it loses focus and
/// reverts on Escape (`PrefsFieldDraft`).
package struct PrefsFieldRow: View {
    /// The label line, also the field's accessibility label.
    let label: String
    /// The field's width, at most the measure.
    let width: CGFloat
    /// The help and the entry error.
    let notes: PrefsFieldNotes
    /// The stored value, written on each commit.
    @Binding var value: String
    /// The text between commits.
    @State private var draft: PrefsFieldDraft
    /// Whether the field has focus.
    @FocusState private var focused: Bool
    /// The display options' contrast, for the error's glyph.
    @Environment(\.fabricContrast) private var contrast

    /// A row editing `value`, the field `width` wide (the measure when not given).
    package init(_ label: String, value: Binding<String>, width: CGFloat = PreferencesRows.measure, notes: PrefsFieldNotes = PrefsFieldNotes()) {
        self.label = label
        self.width = min(width, PreferencesRows.measure)
        self.notes = notes
        _value = value
        _draft = State(initialValue: PrefsFieldDraft(stored: value.wrappedValue))
    }

    /// The entry error's glyph (C69).
    package static let errorSymbol = SymbolUse(.exclamationmarkTriangle, 13)

    /// The row.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            TextField(label, text: $draft.text).labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large)
                .frame(width: width).padding(.top, 6).focused($focused)
                .onSubmit(commit)
                .onExitCommand { draft.revert() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused {
                        commit()
                    }
                }
                .onChange(of: value) { _, newValue in
                    if newValue != draft.stored {
                        draft.storedChanged(to: newValue)
                    }
                }
                .accessibilityLabel(label)
            if let error = notes.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(nsImage: FabricSymbol.image(Self.errorSymbol) ?? NSImage()).renderingMode(.template)
                        .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast))).accessibilityHidden(true)
                    PrefsText(error, role: .prefsDescription, colour: .fixed(.metaText))
                }
                .padding(.top, 4)
            }
            if let help = notes.help {
                PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 4)
            }
        }
        .padding(.bottom, 10)
    }

    /// Writes the typed text when it changed.
    private func commit() {
        if let committed = draft.commit() {
            value = committed
        }
    }
}

/// A button row (C69): push buttons at `.large` (28 pt), natural width, 8 pt apart, never full width.
package struct PrefsButtonRow: View {
    /// The buttons, leading first.
    let buttons: [PrefsButton]

    /// A row of `buttons`.
    package init(_ buttons: [PrefsButton]) {
        self.buttons = buttons
    }

    /// The gap between buttons (C69).
    package static let spacing: CGFloat = 8

    /// The row.
    package var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                Button(button.title, action: button.action).buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(button.title)
            }
        }
        .padding(.bottom, 10)
    }
}

/// Slack's Preferences button (`preferences/045`'s Get a Forwarding Address): 36 pt tall, 12 pt padding, radius 8, a
/// 1 pt `controlEdge` on `cardBackground`, the title in 15 pt Bold `bodyText`; `rowHover` while pressed, dimmed while
/// disabled. Content, never glass.
package struct PrefsButtonStyle: ButtonStyle {
    /// The button's height.
    package static let height: CGFloat = 36
    /// The title's padding at each side.
    package static let padding: CGFloat = 12
    /// The corner radius.
    package static let radius: CGFloat = 8
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether the button can be pressed.
    @Environment(\.isEnabled) private var isEnabled

    /// The style.
    package init() {}

    /// The bordered button.
    package func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .circular)
        configuration.label
            .font(Font(FabricFont.font(.prefsSectionTitle)))
            .foregroundStyle(colour(.bodyText))
            .lineLimit(1)
            .padding(.horizontal, Self.padding)
            .frame(height: Self.height)
            .background(shape.fill(colour(configuration.isPressed ? .rowHover : .cardBackground)))
            .overlay(shape.strokeBorder(colour(.controlEdge), lineWidth: 1))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.5)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// The text size slider row (C69, 3.24, [D36]): an `NSSlider` over `TranscriptScale`'s seven steps with a tick mark on
/// each and values only on the ticks, a small "A" at its leading end and a large one at its trailing end (`metaText`,
/// 11 and 17 pt). VoiceOver reads the label and the step's words.
package struct PrefsSliderRow: View {
    /// The slider's accessibility label ("Text size").
    let label: String
    /// The chosen step.
    @Binding var scale: TranscriptScale
    /// The words VoiceOver reads for a step ("14 points, default").
    let valueDescription: (TranscriptScale) -> String

    /// A slider for `scale`, labelled `label`.
    package init(_ label: String, scale: Binding<TranscriptScale>, valueDescription: @escaping (TranscriptScale) -> String) {
        self.label = label
        _scale = scale
        self.valueDescription = valueDescription
    }

    /// The sizes of the small and the large "A" (3.24).
    package static let letterSizes: [CGFloat] = [11, 17]

    /// The row.
    package var body: some View {
        HStack(spacing: 8) {
            letter(Self.letterSizes[0])
            StepSlider(steps: TranscriptScale.allCases.count, step: scale.rawValue, label: label, valueDescription: valueDescription(scale)) { step in
                if let chosen = TranscriptScale(rawValue: step) {
                    scale = chosen
                }
            }
            .frame(maxWidth: .infinity)
            letter(Self.letterSizes[1])
        }
        .frame(maxWidth: PreferencesRows.measure)
        .padding(.bottom, 10)
    }

    /// An "A" at `size` in `metaText`, hidden from VoiceOver (the slider reads the value).
    private func letter(_ size: CGFloat) -> some View {
        PrefsLetter(size: size).accessibilityHidden(true)
    }
}

/// The slider row's "A" at one size in `metaText`.
struct PrefsLetter: View {
    /// The point size.
    let size: CGFloat
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The letter.
    var body: some View {
        Text(verbatim: "A").font(Font(FabricFont.font(size: size, weight: .regular, design: .standard)))
            .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast)))
    }
}

/// An `NSSlider` with a tick mark on each of `steps` whole values and values only on the ticks, in SwiftUI.
struct StepSlider: NSViewRepresentable {
    /// The number of steps.
    let steps: Int
    /// The chosen step, from 0.
    let step: Int
    /// The accessibility label.
    let label: String
    /// The chosen step's words for VoiceOver.
    let valueDescription: String
    /// Reports a new step.
    let changed: (Int) -> Void

    /// The slider.
    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: 0, minValue: 0, maxValue: Double(max(1, steps - 1)), target: context.coordinator, action: #selector(Coordinator.moved(_:)))
        slider.numberOfTickMarks = steps
        slider.allowsTickMarkValuesOnly = true
        slider.controlSize = .regular
        return slider
    }

    /// Updates the value, the label and the value's words.
    func updateNSView(_ slider: NSSlider, context: Context) {
        slider.integerValue = step
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription(valueDescription)
        context.coordinator.changed = changed
    }

    /// The coordinator that reports moves.
    func makeCoordinator() -> Coordinator {
        Coordinator(changed: changed)
    }

    /// Reports the slider's new step.
    @MainActor
    final class Coordinator: NSObject {
        /// Reports a step.
        var changed: (Int) -> Void

        /// A coordinator reporting to `changed`.
        init(changed: @escaping (Int) -> Void) {
            self.changed = changed
        }

        /// The person moved the slider.
        @objc func moved(_ sender: NSSlider) {
            changed(sender.integerValue)
        }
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

    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The colour scheme the banner is made in.
    @Environment(\.colorScheme) private var colorScheme

    /// The banner at the measure, as tall as its words need there, 12 pt above the section's next row.
    package var body: some View {
        let banner = PrefsBanner(kind: kind, text: text, action: action)
        banner.frame(width: PreferencesRows.measure, height: banner.make(colorScheme: colorScheme, contrast: contrast).height(forWidth: PreferencesRows.measure))
            .padding(.bottom, 12)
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

    /// A banner card in `colorScheme` and `contrast`. The row measures its height on one of its own, detached, since
    /// measuring lays the card out, which the hosted card must not do inside SwiftUI's sizing pass.
    func make(colorScheme: ColorScheme, contrast: ContrastSetting) -> BannerCardView {
        let appearance: DesignAppearance = colorScheme == .dark ? .dark : .light
        return BannerCardView(kind: kind, text: text, actions: [action].compactMap { $0 }, close: nil, contrast: contrast, appearance: appearance)
    }
}

/// An example card (C69, 3.24): "Here's an example:" in `prefsHelp`, 6 pt, then a card of radius 8 on
/// `cardBackground` with a 1 pt `hairline` edge and 12 pt padding, drawing real components at the setting's value.
package struct PrefsExampleCard<Content: View>: View {
    /// The caption ("Here's an example:").
    let caption: String
    /// The components the card draws.
    let content: Content
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A card captioned `caption` around `content`.
    package init(_ caption: String, @ViewBuilder content: () -> Content) {
        self.caption = caption
        self.content = content()
    }

    /// The card's corner radius (C69).
    package static var radius: CGFloat {
        8
    }

    /// The card's padding (C69).
    package static var padding: CGFloat {
        12
    }

    /// The caption and the card.
    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PrefsText(caption, role: .prefsHelp, colour: .fixed(.metaText))
            content.padding(Self.padding).frame(maxWidth: PreferencesRows.measure, alignment: .leading)
                .background(colour(.cardBackground))
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(colour(.hairline), lineWidth: 1))
        }
        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
        .padding(.bottom, 10)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}
