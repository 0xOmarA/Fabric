package import AppKit
package import FabricComponents
internal import FabricCore
package import SwiftUI

/// The placement of a choice's label in Preferences (C69).
package enum PrefsChoiceMark {
    /// The mark's side (26 px at 2x).
    package static let side: CGFloat = ChoiceMarkVariant.preferences(.checkbox).side
    /// The gap between the mark and its title.
    package static let gap: CGFloat = 13
    /// The title's indent from the mark's leading edge: help lines indent to it.
    package static var titleIndent: CGFloat { side + gap }
    /// Where the mark's top sits under its row's top, centred on the title's cap height.
    package static let top: CGFloat = 5

    /// The common choice mark as an image for an AppKit form radio.
    package static func image(_ kind: PrefsChoiceKind, on: Bool, contrast: ContrastSetting) -> NSImage {
        FabricChoiceMark.image(for: kind.variant, isOn: on, contrast: contrast)
    }
}

/// A choice's mark as an `NSButton` (`.switch` or `.radio`) that draws Slack's mark and no title (a title would draw
/// as an ellipsis in the 13 pt mark); the title is the button's accessibility label, so VoiceOver reads "Desktop
/// notifications, checkbox, checked". The pointing hand shows over it and keyboard focus draws the system's ring round
/// the mark (`PrefsChoiceMarkButton`).
struct PrefsChoiceButton: NSViewRepresentable {
    /// Checkbox or radio.
    let kind: PrefsChoiceKind
    /// The title VoiceOver reads.
    let title: String
    /// Whether the mark is on.
    let isOn: Bool
    /// Whether the value is not known, so the checkbox shows the mixed state over `isOn`.
    var isMixed = false
    /// An explanation for a value that has not been read yet.
    var valueDescription: String?
    /// The person pressed the mark.
    let press: () -> Void

    /// The button.
    func makeNSView(context: Context) -> PrefsChoiceMarkButton {
        let button = PrefsChoiceMarkButton(kind: kind, isOn: isOn, label: title)
        button.target = context.coordinator
        button.action = #selector(Coordinator.pressed(_:))
        return button
    }

    /// Updates the native button from the current binding and environment.
    func updateNSView(_ button: PrefsChoiceMarkButton, context: Context) {
        if isMixed {
            button.showMixed(label: title, contrast: context.environment.fabricContrast)
        } else {
            button.show(isOn: isOn, label: title, contrast: context.environment.fabricContrast)
        }
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilityValueDescription(valueDescription)
        context.coordinator.press = press
    }

    /// The mark's size.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PrefsChoiceMarkButton, context: Context) -> CGSize? {
        CGSize(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side)
    }

    /// The coordinator that reports presses.
    func makeCoordinator() -> Coordinator {
        Coordinator(press: press)
    }

    /// Reports the person's press.
    @MainActor
    final class Coordinator: NSObject {
        /// The press.
        var press: () -> Void

        /// A coordinator running `press`.
        init(press: @escaping () -> Void) {
            self.press = press
        }

        /// The person pressed the button.
        @objc func pressed(_ sender: NSButton) {
            press()
        }
    }
}

/// The shared native choice button hosted by a Preferences row.
typealias PrefsChoiceMarkButton = FabricChoiceMark

/// Binds the Settings select to its typography, contrast and cursor.
package final class PrefsSelectButton: MenuPickerView {
    /// The pointing hand while the pointer is over the enabled select.
    package let pointerHand = PointerHand()
    /// The measured C69 select height.
    package static let height = SelectMetrics.height
    /// The select's least width.
    package static let minimumWidth: CGFloat = 240
    /// The trailing glyph: Slack's select caret on its 20 pt canvas.
    package static var chevron: NSImage { SlackComposerGlyph.caretDown.image(side: SelectMetrics.preferences.glyphSide) }
    /// The display options' contrast.
    var contrast: ContrastSetting = .standard {
        didSet {
            setColours(attributes: Self.attributes(in: contrast), colours: Self.colours(in: contrast, raised: raised))
        }
    }
    /// Whether the select sits on the raised fill, as Slack's device selects do.
    var raised = false {
        didSet {
            if raised != oldValue {
                setColours(attributes: Self.attributes(in: contrast), colours: Self.colours(in: contrast, raised: raised))
            }
        }
    }

    /// Whether the native picker draws its focused face.
    package var isFocused: Bool { showsFocus }

    /// Requests the native focused face in the gallery or a host test.
    package func showFocusLook(_ focused: Bool) {
        setFocusDecoration(focused)
    }

    /// A native picker with the measured preferences face.
    package init() {
        super.init(
            glyph: Self.chevron, font: FabricFont.font(.prefsBody),
            attributes: Self.attributes(in: .standard), colours: Self.colours(in: .standard))
        pointerHand.install(on: self)
    }

    /// Selects are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The C69 title's type, with a disabled role for an unavailable select.
    private static func attributes(in contrast: ContrastSetting) -> (NSAppearance, Bool) -> [NSAttributedString.Key: Any] {
        { native, enabled in
            let appearance = DesignAppearance(native, contrast: contrast)
            var attributes = FabricFont.attributes(.prefsBody)
            attributes[.paragraphStyle] = nil
            attributes[.foregroundColor] = FabricColor.resolved(enabled ? .bodyText : .disabledGlyph, in: appearance).color
            return attributes
        }
    }

    /// Resolves the settings fill, edge, glyph and halo at their current focus.
    private static func colours(in contrast: ContrastSetting, raised: Bool = false) -> (NSAppearance, Bool) -> SelectColours {
        { native, focused in
            let appearance = DesignAppearance(native, contrast: contrast)
            let link = FabricColor.resolved(.link, in: appearance).color
            return SelectColours(
                fill: FabricColor.resolved(raised ? .suggestionFill : .cardBackground, in: appearance).color,
                edge: focused ? link : FabricColor.resolved(.dialogFieldEdge, in: appearance).color,
                ink: FabricColor.resolved(.listButtonText, in: appearance).color, halo: link.withAlphaComponent(SlackFocus.haloOpacity))
        }
    }
}

/// Slack's input chrome (C69, `preferences/003`'s keyword field): 36 pt tall, radius 8, a 1 pt `controlEdge` on
/// `cardBackground`, the text in 15 pt `prefsBody` 12 pt in; focused, Slack's focus look (`SlackFocus`: a 1 pt `link`
/// edge in a 4 pt halo of `link` at 30%), never the system's focus ring.
package struct PrefsFieldChrome: ViewModifier {
    /// Whether the field has focus.
    let focused: Bool
    /// Whether it is the taller field with the larger text.
    var large = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The field's height.
    package static let height = TextFieldChromeVariant.lineHeight
    /// The text's inset.
    package static let inset = TextFieldChromeVariant.inset
    /// The radius.
    package static let radius = TextFieldChromeVariant.radius
    /// The focus halo's width.
    package static var halo: CGFloat { SlackFocus.halo }

    /// The chrome around `content`.
    package func body(content: Content) -> some View {
        content.textFieldStyle(.plain).focusEffectDisabled().font(Font(large ? PrefsTextField.largeFont : FabricFont.font(.prefsBody)))
            .foregroundStyle(colour(.bodyText))
            .modifier(
                TextFieldChrome(
                    variant: large ? .large : .line, focused: focused, fill: colour(.cardBackground), outline: colour(.controlEdge),
                    focus: colour(.link), haloWidth: Self.halo, haloOpacity: SlackFocus.haloOpacity))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// Slack's input chrome on any view (C69).
extension View {
    /// Slack's input chrome around a text or secure field, focused or not (C69).
    package func prefsField(focused: Bool, large: Bool = false) -> some View {
        modifier(PrefsFieldChrome(focused: focused, large: large))
    }
}

/// A text field in Slack's input chrome that tracks its own focus (C69).
package struct PrefsTextInput: View {
    /// The placeholder and accessibility label.
    let label: String
    /// The text.
    @Binding var text: String

    /// An optional action for Escape while the field is being edited.
    let exit: (() -> Void)?

    /// A field for `text`, labelled `label`.
    package init(_ label: String, text: Binding<String>, exit: (() -> Void)? = nil) {
        self.label = label
        _text = text
        self.exit = exit
    }

    /// The field: AppKit's text field inside Slack's chrome (`PrefsTextField`), since SwiftUI's `TextField` never hands
    /// a value an assistive application sets (a password manager's fill, VoiceOver, Voice Control) to its binding.
    package var body: some View {
        FocusedTextInput { focus in
            PrefsTextField(label: label, placeholder: label, text: $text, focused: focus, exit: exit)
                .prefsField(focused: focus.wrappedValue)
        }
    }
}

/// A text field in Slack's input chrome whose text an assistive application can fill: an `AccessibleTextField`, so a value
/// set through Accessibility (Voice Control, a password manager's fill, the acceptance runner) reaches `text` as typing
/// does, which SwiftUI's own `TextField` does not promise. For short codes a person types to confirm something, such as a
/// recovery key's last group.
package struct PrefsFillableInput: View {
    /// The accessibility label.
    let label: String
    /// The text.
    @Binding var text: String

    /// A field for `text`, labelled `label`.
    package init(_ label: String, text: Binding<String>) {
        self.label = label
        _text = text
    }

    /// The field.
    package var body: some View {
        FocusedTextInput { focus in
            PrefsSecureField(label: label, text: $text, content: nil, limit: nil, focused: focus, secure: false)
                .prefsField(focused: focus.wrappedValue)
        }
    }
}

/// The wrapping Settings field: like a text view, the keyboard comes back to where its caret was rather than selecting
/// the whole draft (B-95). A click still places the caret where it lands.
final class PrefsAreaField: AccessibleTextField {
    /// The caret kept while the field does not have the keyboard.
    private var caret = FormCaretMemory()

    /// Takes the keyboard and puts the kept caret back in place of AppKit's select-all.
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        caret.restore(in: self)
        return true
    }

    /// Keyboard navigation selects a field's whole text once it has the keyboard (Tab, Shift-Tab); the area puts its
    /// kept caret back instead.
    override func selectText(_ sender: Any?) {
        super.selectText(sender)
        caret.restore(in: self)
    }

    /// Keeps the caret as the field gives the keyboard away.
    override func textDidEndEditing(_ notification: Notification) {
        caret.remember(from: self)
        super.textDidEndEditing(notification)
    }
}

/// Slack's text area (C69, `preferences/003`'s keyword area, the report's reason): a plain Lato text that grows from
/// `lines` lines to `maxLines`, 12 pt in at the sides and 13 pt at the top and bottom, inside a 1 pt `controlEdge` on
/// `cardBackground` at radius 8 (44 pt tall for one line, as Slack's keyword area measures); focused, Slack's focus look
/// (`SlackFocus`), never the system's bezel or focus ring.
package struct PrefsTextArea: View {
    /// The placeholder and accessibility label.
    let label: String
    /// The text.
    @Binding var text: String
    /// The fewest lines it shows.
    let lines: Int
    /// The most lines it grows to before it scrolls.
    let maxLines: Int
    /// Runs when the area loses focus or Return is pressed.
    let commit: () -> Void
    /// Hears the area take and lose focus (after `commit` when it loses it).
    let focusChanged: (Bool) -> Void
    /// Whether the area has focus, as its field says.
    @State private var focused = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// An area for `text`, labelled `label`, `lines` to `maxLines` lines tall, running `commit` on Return and when it
    /// loses focus, and telling `focusChanged` when it takes and loses focus.
    package init(
        _ label: String, text: Binding<String>, lines: Int = 1, maxLines: Int = 4, commit: @escaping () -> Void = {},
        focusChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.label = label
        _text = text
        self.lines = lines
        self.maxLines = max(lines, maxLines)
        self.commit = commit
        self.focusChanged = focusChanged
    }

    /// The text's inset at the sides.
    package static let sideInset = TextFieldChromeVariant.inset
    /// The text's inset at the top and bottom: Lato's 18 pt line at 15 pt in a 44 pt area.
    package static let verticalInset = TextFieldChromeVariant.areaInset

    /// The area.
    package var body: some View {
        PrefsTextField(label: label, placeholder: label, text: $text, focused: $focused, lines: lines...maxLines, submit: commit)
            .modifier(
                TextFieldChrome(
                    variant: .area, focused: focused, fill: colour(.cardBackground), outline: colour(.controlEdge),
                    focus: colour(.link), haloWidth: SlackFocus.halo, haloOpacity: SlackFocus.haloOpacity))
            .onChange(of: focused) { _, isFocused in
                if !isFocused {
                    commit()
                }
                focusChanged(isFocused)
            }
            .accessibilityLabel(label)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// A secure field in Slack's input chrome that tracks its own focus, with the content type the system's password
/// features read (C69, 3.24.2).
package struct PrefsSecureInput: View {
    /// The accessibility label.
    let label: String
    /// The text.
    @Binding var text: String
    /// The content type: `.password` for a current password, `.newPassword` where the system offers a strong one.
    let content: NSTextContentType?
    /// The most it takes and who hears of a larger entry (a recovery key field); nil takes any length.
    let limit: EntryLimit?
    /// The words the empty field shows, saying what it takes; nil shows none.
    let placeholder: String?

    /// A secure field for `text`, labelled `label`, taking at most `limit`, showing `placeholder` while empty.
    package init(_ label: String, text: Binding<String>, content: NSTextContentType? = nil, limit: EntryLimit? = nil, placeholder: String? = nil) {
        self.label = label
        _text = text
        self.content = content
        self.limit = limit
        self.placeholder = placeholder
    }

    /// The field: AppKit's secure field inside Slack's chrome, since SwiftUI's `SecureField` never hands a value set
    /// through Accessibility (a password manager's fill, Voice Control, the acceptance runner) to its binding, which
    /// left a sheet's Continue disabled with the password filled in.
    package var body: some View {
        FocusedTextInput { focus in
            PrefsSecureField(label: label, text: $text, content: content, limit: limit, focused: focus, placeholder: placeholder)
                .prefsField(focused: focus.wrappedValue)
        }
    }
}

/// The secure field of `PrefsSecureInput`: an `AccessibleSecureField`, borderless, in the chrome's ink, whose typed and
/// Accessibility-set text reach `text` alike, and whose editing reaches `focused`.
struct PrefsSecureField: NSViewRepresentable {
    /// The bullets' font: the system font, whose bullets AppKit's secure cell and secure field editor draw on the line's
    /// centre, so the chrome centres them with the insertion point (Lato's sat 1.5 pt low, measured at 2x); 13 pt keeps
    /// them the size Lato's 15 pt drew.
    static let secretFont = FabricFont.prefsSecret

    /// What VoiceOver reads it as.
    let label: String
    /// The text.
    @Binding var text: String
    /// The content type the system's password suggestions read.
    let content: NSTextContentType?
    /// The most it takes, and who hears of a larger entry.
    let limit: EntryLimit?
    /// Whether the field is being edited, which draws the chrome's focus look.
    var focused: Binding<Bool>

    /// Whether the text shows as bullets; false draws it in the clear, in the chrome's body font.
    var secure = true
    /// The words the empty field shows; nil shows none.
    var placeholder: String?

    /// The field.
    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField
        if secure {
            let secret = AccessibleSecureField()
            secret.entryLimit = limit
            field = secret
        } else {
            field = AccessibleTextField()
        }
        context.coordinator.configureChrome(
            for: field, font: secure ? Self.secretFont : FabricFont.font(.prefsBody), ink: FabricColor.color(.bodyText))
        if let placeholder {
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder, attributes: [.font: FabricFont.font(.prefsBody), .foregroundColor: FabricColor.color(.metaText)])
        }
        field.contentType = content
        field.cell?.isScrollable = true
        context.coordinator.install(on: field, label: label, value: text, sendsCommands: false)
        return field
    }

    /// Follows the form's value and availability while keeping the secure editor itself.
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.callbacks = callbacks
        context.coordinator.show(text, in: field, enabled: context.environment.isEnabled, label: label)
        context.coordinator.follow(focus: focused.wrappedValue, in: field)
    }

    /// The native text and secure field edit binding.
    func makeCoordinator() -> TextFieldEditor {
        TextFieldEditor(callbacks)
    }

    /// Hands native changes and focus to the current SwiftUI form.
    private var callbacks: TextFieldCallbacks {
        TextFieldCallbacks(changed: { value in
            text = value
            if value.isEmpty {
                Log.ui.debug("secure field: the form heard a change, now empty")
            } else {
                Log.ui.debug("secure field: the form heard a change, not empty")
            }
        }, focusChanged: { focused.wrappedValue = $0 })
    }
}

/// The text field of Settings' text inputs (`PrefsTextInput`, `PrefsTextArea`, a Preferences row's field, the status,
/// a device's new name): an `AccessibleTextField`, borderless, in the chrome's font and ink, whose typed text and the
/// text an assistive application sets or inserts reach `text` alike (`AccessibleTextFieldCell`), whose editing reaches
/// `focused`, whose Return runs `submit` and whose Escape runs `exit`. With `lines` it wraps and grows from the
/// range's lower bound to its upper bound of lines; Option-Return puts a new line in it.
package struct PrefsTextField: NSViewRepresentable {
    /// What VoiceOver reads it as.
    let label: String
    /// What it shows while empty.
    let placeholder: String
    /// The text.
    @Binding var text: String
    /// Whether the field is being edited, which draws the chrome's focus look; nil when nothing reads it.
    let focused: Binding<Bool>?
    /// Whether the field takes the keyboard focus once it is shown (a sheet's one field).
    let takesFocus: Bool
    /// The lines a wrapping field shows; nil for one line.
    let lines: ClosedRange<Int>?
    /// What Return does; nil leaves Return to the field.
    let submit: (() -> Void)?
    /// What Escape does; nil leaves Escape to the window.
    let exit: (() -> Void)?
    /// Whether it shows the large chrome's larger text.
    let large: Bool
    /// Escape clears the search before it reaches the rest of the sheet.
    let clearsSearchOnEscape: Bool

    /// A field for `text`, read as `label`, showing `placeholder` while empty.
    package init(
        label: String, placeholder: String, text: Binding<String>, focused: Binding<Bool>? = nil, takesFocus: Bool = false,
        lines: ClosedRange<Int>? = nil, large: Bool = false, clearsSearchOnEscape: Bool = false,
        submit: (() -> Void)? = nil, exit: (() -> Void)? = nil
    ) {
        self.large = large
        self.clearsSearchOnEscape = clearsSearchOnEscape
        self.label = label
        self.placeholder = placeholder
        _text = text
        self.focused = focused
        self.takesFocus = takesFocus
        self.lines = lines
        self.submit = submit
        self.exit = exit
    }

    /// The font, the chrome's.
    static var font: NSFont { FabricFont.font(.prefsBody) }
    /// The large chrome's font, Slack's status field text.
    static var largeFont: NSFont { FabricFont.font(size: 18, weight: .regular, design: .standard) }
    /// This field's font.
    private var font: NSFont { large ? Self.largeFont : Self.font }

    /// The field: a one-line field draws its resting text on the field editor's line (`SetupTextInput`), so a click
    /// moves neither the text nor the placeholder (the centring of 3.22.2); a wrapping one is a plain field.
    package func makeNSView(context: Context) -> AccessibleTextField {
        let field = takesFocus || lines == nil ? SetupTextInput() : PrefsAreaField()
        field.requestsInitialEditorFocus = takesFocus
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        context.coordinator.configureChrome(
            for: field, font: font, ink: FabricColor.color(.bodyText), placeholder: (placeholder, FabricColor.color(.placeholder)))
        if lines != nil {
            field.usesSingleLineMode = false
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.lineBreakMode = .byWordWrapping
            field.maximumNumberOfLines = 0
        } else {
            field.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
        }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.install(on: field, label: label, value: text, sendsCommands: true)
        return field
    }

    /// Follows a form revert, a cleared field or a change in availability.
    package func updateNSView(_ field: AccessibleTextField, context: Context) {
        context.coordinator.callbacks = callbacks
        context.coordinator.clearsSearchOnEscape = clearsSearchOnEscape
        context.coordinator.show(text, in: field, enabled: context.environment.isEnabled, label: label)
        context.coordinator.follow(focus: focused?.wrappedValue == true, in: field)
    }

    /// Measures the native line height and the word wrapping of the field.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView field: AccessibleTextField, context: Context) -> CGSize? {
        TextFieldEditor.fittingSize(for: field, width: proposal.width, font: font, lines: lines)
    }

    /// The native editor's delegate and command receiver.
    package func makeCoordinator() -> TextFieldEditor {
        TextFieldEditor(callbacks)
    }

    /// Hands current values and commands to the reusable native editor.
    private var callbacks: TextFieldCallbacks {
        TextFieldCallbacks(changed: { text = $0 }, focusChanged: { focused?.wrappedValue = $0 }, submit: submit, cancel: exit)
    }
}

/// A Settings control's hover and pointing hand follow the events delivered to its tracking area. The event carries
/// the pointer's position in the receiving window, which also lets offscreen fixtures supply their own positions.
/// Disabled controls drop their hover and hand. Tests observe the cursor shape through a recorder.
struct PrefsPointer: ViewModifier {
    /// The cursor every Settings control shares when no test hands one: the system's cursor is one, and a hand one
    /// control showed is taken away only by that control (`PointerCursor.leave(holder:)`).
    @MainActor static let common = PointerCursor()
    /// Hears whether the pointer is over the enabled view.
    let hovered: (Bool) -> Void
    /// Whether the view takes a click.
    @Environment(\.isEnabled) private var isEnabled
    /// A test's cursor, or nil for the shared one.
    @Environment(\.prefsPointerCursor) private var shared

    /// The view, hearing the pointer.
    func body(content: Content) -> some View {
        content
            .overlay(
                ControlHoverRegion(enabled: isEnabled) { over, holder in
                    let cursor = shared ?? Self.common
                    if over {
                        cursor.follow(.pointingHand, holder: holder)
                    } else {
                        cursor.leave(holder: holder)
                    }
                    hovered(over)
                })
    }
}

/// The shared tracking area used by the Settings hosts.
typealias PrefsHoverView = ControlHoverView

/// Settings' SwiftUI views take the pointer through `PrefsPointer`.
extension View {
    /// The pointing hand while the pointer is over this enabled view, and `hovered` told whether it is (`PrefsPointer`).
    func prefsPointer(hovered: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(PrefsPointer(hovered: hovered))
    }
}

/// The cursor a test hands Settings' SwiftUI controls.
extension EnvironmentValues {
    /// The cursor the Settings window's SwiftUI controls show their pointer through: a test's recorder, or nil for each
    /// control's own (`PrefsPointer`).
    @Entry var prefsPointerCursor: PointerCursor? = nil
}

/// A plain icon button of Settings (the window's and a sheet's close ×, a list card's remove ×; DESIGN 2.11, C67), drawn
/// as the icon button (`IconButtonView`): no fill at rest, the icon button's hover wash on the header's 8 pt plate while
/// the pointer is over it and that wash once more while it is pressed, the pointing hand over it. The label sets the
/// plate's size.
struct PrefsPlainButtonStyle: ButtonStyle {
    /// The button: its face in the state the pointer and the mouse put it in.
    func makeBody(configuration: Configuration) -> some View {
        PrefsStatefulButton(configuration: configuration) { state, contrast in
            Self.face(configuration.label, state: state, contrast: contrast)
        }
    }

    /// What a plain button showing `label` draws in `state`.
    static func face<Label: View>(_ label: Label, state: ContentButtonState, contrast: ContrastSetting) -> some View {
        let geometry = SettingsButtonGeometry.icon
        let fill = PrefsButtonLook.iconPlate(in: state, contrast: contrast)
        return label
            .background(ButtonBackground(geometry: geometry, fill: fill))
            .contentShape(geometry.hitShape)
    }
}

/// The close × of a modal's header, as Slack's Preferences draws it: the icon grey on no plate at rest, near white on
/// `modalCloseHover` under the pointer, with the same press feedback as a native sheet.
struct PrefsCloseButtonStyle: ButtonStyle {
    /// The button: its glyph and plate in the state the pointer and the mouse put it in.
    func makeBody(configuration: Configuration) -> some View {
        PrefsStatefulButton(configuration: configuration) { state, contrast in
            let geometry = SettingsButtonGeometry.icon
            configuration.label
                .foregroundStyle(Self.colour(state == .rest ? .bodyIconGlyph : .listButtonText, contrast: contrast))
                .background(ButtonBackground(geometry: geometry, fill: PrefsButtonLook.colour(of: .modalClose, in: state, contrast: contrast)))
                .contentShape(geometry.hitShape)
        }
    }

    /// `role` in `contrast`.
    private static func colour(_ role: ColourRole, contrast: ContrastSetting) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// A selectable outlined tile of Preferences, Slack's colour mode button or theme card: a mark and a bold label, ringed
/// when chosen. VoiceOver reads it as a button that is selected when chosen.
struct PrefsChoiceTile<Mark: View>: View {
    /// How the tile lays out its mark and label.
    enum Layout {
        /// Mark and label centred, the colour mode buttons.
        case centred
        /// Mark at the leading edge with the label after it, the theme cards.
        case leading
    }

    /// The label.
    let title: String
    /// Whether this is the current choice.
    let chosen: Bool
    /// The layout.
    let layout: Layout
    /// The person chose the tile.
    let choose: () -> Void
    /// The glyph or swatch before the label.
    let mark: Mark

    /// A tile titled `title` with `mark` before the label.
    init(_ title: String, chosen: Bool, layout: Layout, choose: @escaping () -> Void, @ViewBuilder mark: () -> Mark) {
        self.title = title
        self.chosen = chosen
        self.layout = layout
        self.choose = choose
        self.mark = mark()
    }

    /// The tile.
    var body: some View {
        Button(action: choose) {
            HStack(spacing: layout == .centred ? 8 : 12) {
                mark
                PrefsText(title, role: .prefsTileLabel, colour: .fixed(.bodyText))
            }
            .padding(.leading, layout == .centred ? 0 : 9)
            .frame(maxWidth: .infinity, alignment: layout == .centred ? .center : .leading)
            .frame(height: layout == .centred ? 40 : 58)
        }
        .buttonStyle(PrefsChoiceTileStyle(chosen: chosen, radius: layout == .centred ? 8 : 4, ringWidth: layout == .centred ? 2 : 1))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// A glyph mark drawn at `side` in the label's colour.
    static func glyph(_ glyph: SlackComposerGlyph, side: CGFloat, contrast: ContrastSetting) -> some View {
        Image(nsImage: glyph.image(side: side)).renderingMode(.template)
            .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.bodyText), contrast: contrast)))
    }
}

/// A choice tile's outline: the list button's edge, and when chosen the ring laid one point outside it.
private struct PrefsChoiceTileStyle: ButtonStyle {
    /// Whether the tile is the current choice.
    let chosen: Bool
    /// The corner radius.
    let radius: CGFloat
    /// The ring's width; a wide ring covers the edge.
    let ringWidth: CGFloat

    /// The tile's label over its outline.
    func makeBody(configuration: Configuration) -> some View {
        PrefsStatefulButton(configuration: configuration) { _, contrast in
            let edge: ColourRole = chosen ? .dialogFieldEdge : .listButtonEdge
            configuration.label
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .overlay {
                    RoundedRectangle(cornerRadius: radius).strokeBorder(Color(nsColor: FabricColor.color(.fixed(edge), contrast: contrast)), lineWidth: 1)
                }
                .overlay {
                    if chosen {
                        RoundedRectangle(cornerRadius: radius + 1)
                            .strokeBorder(Color(nsColor: FabricColor.color(.fixed(.choiceTileRing), contrast: contrast)), lineWidth: ringWidth)
                            .padding(-1)
                    }
                }
        }
    }
}

/// A Settings button's body that knows whether the pointer is over it (`PrefsPointer`) and whether it is pressed, and
/// draws `content` for that state: pressed over hovered over rest.
struct PrefsStatefulButton<Content: View>: View {
    /// The style's configuration.
    let configuration: ButtonStyleConfiguration
    /// The look in a state.
    let content: (ContentButtonState, ContrastSetting) -> Content
    /// Whether the pointer is over the enabled button.
    @State private var hovered = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A body of `configuration` drawn by `content`.
    init(configuration: ButtonStyleConfiguration, @ViewBuilder content: @escaping (ContentButtonState, ContrastSetting) -> Content) {
        self.configuration = configuration
        self.content = content
    }

    /// The button in its state.
    var body: some View {
        content(ContentButtonState.of(pressed: configuration.isPressed, hovered: hovered), contrast).prefsPointer { hovered = $0 }
    }
}

/// How a Settings button's state follows the mouse and the pointer.
extension ContentButtonState {
    /// The state a Settings button draws: pressed over hovered over rest.
    static func of(pressed: Bool, hovered: Bool) -> ContentButtonState {
        ContentButtonState(ButtonFaceState(interaction: InteractionState(isHovered: hovered, isPressed: pressed)))
    }
}

/// The colours of Settings' SwiftUI buttons in each state, from `ContentButtonLook` (the content buttons' rules, so a
/// Settings button and a window button darken alike), resolved in whichever appearance draws them.
nonisolated enum PrefsButtonLook {
    /// `style`'s fill in `state` as a colour that resolves in the appearance it draws in, in `contrast`; clear where the
    /// style has none.
    static func colour(of style: ContentButtonStyle, in state: ContentButtonState, contrast: ContrastSetting) -> NSColor {
        NSColor(name: nil) { appearance in
            ContentButtonLook.fill(of: style, in: state, appearance: DesignAppearance(appearance, contrast: contrast)) ?? .clear
        }
    }

    /// A Settings icon button's plate in `state`, the icon button's (`iconButtonHover`): none at rest, the hover wash,
    /// and the wash once more while pressed.
    static func iconPlate(in state: ContentButtonState, contrast: ContrastSetting) -> NSColor? {
        guard state != .rest else {
            return nil
        }
        return NSColor(name: nil) { native in
            let hover = FabricColor.resolved(.iconButtonHover, in: DesignAppearance(native, contrast: contrast)).color
            return state == .pressed ? hover.withAlphaComponent(min(1, hover.alphaComponent * 2)) : hover
        }
    }
}
