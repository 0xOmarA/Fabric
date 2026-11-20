package import AppKit
import FabricComponents
internal import FabricCore
package import SwiftUI

/// Slack's Preferences choice marks (C69, `preferences/003`, `004`, `040`, `059`): a 13 pt checkbox of radius 2 and a
/// 13 pt radio. Checked, the box fills with `prefsChoiceFill` under a `prefsChoiceMark` check; chosen, the radio draws a
/// 1 pt `prefsChoiceFill` ring around `prefsChoiceMark` and an 8 pt dot of the fill (`preferences/040` and the 2026
/// capture `059` both measure a 16 px dot in a 26 px radio at 2x) (Slack's own blue, white marks in light and
/// its pale blue with dark marks in dark, `preferences/005`, `search/055`). Off, both draw a 1 pt `prefsChoiceEdge` edge around
/// `prefsChoiceWell`. They are Fabric's drawing on system buttons: VoiceOver, the keyboard and the disabled look stay
/// AppKit's.
nonisolated package enum PrefsChoiceKind: Sendable, Hashable {
    /// A checkbox.
    case checkbox
    /// A radio.
    case radio
}

/// The marks' measures and drawing.
package enum PrefsChoiceMark {
    /// The mark's side (Slack's box and radio measure 26 px at 2x).
    package static let side: CGFloat = 13
    /// The gap between the mark and its title (Slack's title starts 26.5 pt from the box's leading edge).
    package static let gap: CGFloat = 13
    /// The title's indent from the mark's leading edge: help lines indent to it.
    package static var titleIndent: CGFloat { side + gap }
    /// The box's corner radius.
    package static let boxRadius: CGFloat = 2
    /// The chosen radio's dot (16 px at 2x in `preferences/040` and `059`).
    package static let dot: CGFloat = 8
    /// Where the mark's top sits under its row's top: centred on the title's cap height, which sits 2 pt (half the
    /// 22 pt line's leading) plus Lato's 4 pt over its cap below the line's top.
    package static let top: CGFloat = 5

    /// The mark of `kind`, on or off, drawn in the appearance it is drawn in.
    package static func image(_ kind: PrefsChoiceKind, on: Bool, contrast: ContrastSetting) -> NSImage {
        let fill = FabricColor.color(.fixed(.prefsChoiceFill), contrast: contrast)
        let edge = FabricColor.color(.fixed(.prefsChoiceEdge), contrast: contrast)
        let well = FabricColor.color(.fixed(.prefsChoiceWell), contrast: contrast)
        let mark = FabricColor.color(.fixed(.prefsChoiceMark), contrast: contrast)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            let inset = rect.insetBy(dx: 0.5, dy: 0.5)
            switch (kind, on) {
            case (.checkbox, true):
                fill.setFill()
                NSBezierPath(roundedRect: rect, xRadius: boxRadius, yRadius: boxRadius).fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: 3.1, y: 6.7))
                tick.line(to: NSPoint(x: 5.5, y: 9.1))
                tick.line(to: NSPoint(x: 10, y: 4))
                tick.lineWidth = 1.6
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                mark.setStroke()
                tick.stroke()
            case (.checkbox, false):
                let box = NSBezierPath(roundedRect: inset, xRadius: boxRadius, yRadius: boxRadius)
                well.setFill()
                box.fill()
                edge.setStroke()
                box.lineWidth = 1
                box.stroke()
            case (.radio, true):
                let ring = NSBezierPath(ovalIn: inset)
                mark.setFill()
                ring.fill()
                fill.setStroke()
                ring.lineWidth = 1
                ring.stroke()
                fill.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: (side - dot) / 2, dy: (side - dot) / 2)).fill()
            case (.radio, false):
                let ring = NSBezierPath(ovalIn: inset)
                well.setFill()
                ring.fill()
                edge.setStroke()
                ring.lineWidth = 1
                ring.stroke()
            }
            return true
        }
        return image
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
    /// The person pressed the mark.
    let press: () -> Void

    /// The button.
    func makeNSView(context: Context) -> PrefsChoiceMarkButton {
        let button = PrefsChoiceMarkButton(kind: kind)
        button.target = context.coordinator
        button.action = #selector(Coordinator.pressed(_:))
        return button
    }

    /// Updates the title, the marks in the environment's contrast and the state. Setting a radio's image makes AppKit's
    /// cell report a checkbox, so the role is named after the images.
    func updateNSView(_ button: PrefsChoiceMarkButton, context: Context) {
        let contrast = context.environment.fabricContrast
        button.setVoiceOverLabel(title)
        button.image = PrefsChoiceMark.image(kind, on: false, contrast: contrast)
        button.alternateImage = PrefsChoiceMark.image(kind, on: true, contrast: contrast)
        button.setVoiceOverRole(kind == .checkbox ? .checkBox : .radioButton)
        button.state = isOn ? .on : .off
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

/// The mark of a Settings checkbox or radio: a borderless image button that shows the pointing hand where a click on it
/// acts (`PointerHand`) and, while it has keyboard focus, the system's focus ring round the mark's shape (a 2 pt-radius
/// square or a circle), since the system's ring round a borderless image button would follow nothing (C69: the keyboard
/// stays the system's; DESIGN 3.0: every control in the key-view loop shows where focus is).
final class PrefsChoiceMarkButton: NSButton {
    /// Checkbox or radio.
    let kind: PrefsChoiceKind
    /// The pointing hand.
    let pointerHand = PointerHand()

    /// A mark of `kind`.
    init(kind: PrefsChoiceKind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: PrefsChoiceMark.side, height: PrefsChoiceMark.side))
        title = ""
        setButtonType(kind == .checkbox ? .switch : .radio)
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .exterior
        pointerHand.install(on: self)
    }

    /// Marks are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// A first click from another app only brings the window forward: some of these switches change at once what other
    /// people see (Show when I'm online, Share my time zone, Allow invitations, an address others can find me by), and
    /// one mark serves every switch (the lead's rule of 2026-11-13 21:44: a first click never does what others see).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The ring's shape: the whole mark.
    override var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The mark's shape, which the system draws its focus ring round.
    override func drawFocusRingMask() {
        Self.markShape(kind, in: bounds).fill()
    }

    /// The outline of a mark of `kind` filling `rect`: the checkbox's rounded square or the radio's circle.
    static func markShape(_ kind: PrefsChoiceKind, in rect: NSRect) -> NSBezierPath {
        switch kind {
        case .checkbox: NSBezierPath(roundedRect: rect, xRadius: PrefsChoiceMark.boxRadius, yRadius: PrefsChoiceMark.boxRadius)
        case .radio: NSBezierPath(ovalIn: rect)
        }
    }
}

/// One choice line (C69): Slack's mark, its title in `prefsBody` 13 pt after it, and an optional help line under the
/// title in 15/22 `metaText`, as Slack's "Includes external people…" is (`preferences/057`: 15 pt, the label's cap
/// height, in Slack's secondary ink, which measures #515151 at its darkest). Each text line
/// is 22 pt tall; clicking the title presses the mark, so the pointing hand shows over the title as over the mark.
struct PrefsChoiceLine: View {
    /// Checkbox or radio.
    let kind: PrefsChoiceKind
    /// The title.
    let title: String
    /// The help line.
    let help: String?
    /// Whether the mark is on.
    let isOn: Bool
    /// The title's colour.
    let titleColour: PaintRole
    /// The help line's colour.
    let helpColour: PaintRole
    /// The press.
    let press: () -> Void
    /// Whether the row can be changed.
    @Environment(\.isEnabled) private var isEnabled

    /// The line.
    var body: some View {
        HStack(alignment: .top, spacing: PrefsChoiceMark.gap) {
            PrefsChoiceButton(kind: kind, title: title, isOn: isOn, press: press)
                .frame(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side).padding(.top, PrefsChoiceMark.top)
            VStack(alignment: .leading, spacing: 0) {
                PrefsText(title, role: .prefsBody, colour: titleColour).padding(.vertical, PrefsChoiceLine.halfLeading)
                    .contentShape(Rectangle()).onTapGesture { if isEnabled { press() } }.prefsPointer().accessibilityHidden(true)
                if let help {
                    PrefsText(help, role: .prefsDescription, colour: helpColour).padding(.vertical, PrefsChoiceLine.halfLeading)
                }
            }
        }
    }

    /// Half the 4 pt between Lato's 18 pt line and the 22 pt line Slack sets it on, above and below each line.
    static let halfLeading: CGFloat = 2
}

/// Slack's select (C69, `preferences/003`'s "Everything"): 36 pt tall, radius 8, a 1 pt `controlEdge` on
/// `cardBackground`, the chosen item in 15 pt `prefsBody` 12 pt in, a `chevron.down` 12 pt from the trailing edge;
/// focused, Slack's focus look (`SlackFocus`: a 1 pt `link` edge in a 4 pt halo). An `NSPopUpButton` underneath, so the
/// menu, the keyboard and VoiceOver are AppKit's. The pointing hand shows over it (`PointerHand`).
package final class PrefsSelectButton: NSPopUpButton {
    /// The pointing hand while the pointer is over the enabled select.
    package let pointerHand = PointerHand()
    /// The select's height.
    package static let height: CGFloat = 36
    /// The select's least width.
    package static let minimumWidth: CGFloat = 240
    /// The title's leading inset and the chevron's trailing inset.
    package static let inset: CGFloat = 12
    /// The radius.
    package static let radius: CGFloat = 8
    /// The chevron.
    package static let chevron = SymbolUse(.chevronDown, 11, .semibold)
    /// The display options' contrast.
    var contrast: ContrastSetting = .standard {
        didSet { needsDisplay = true }
    }

    /// A select.
    package init() {
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        focusRingType = .none
        font = FabricFont.font(.prefsBody)
        pointerHand.install(on: self)
    }

    /// Not used.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The box is the select's alignment rectangle; the frame reaches `SlackFocus.halo` past it on every side for the
    /// focus halo, which is drawn inside the bounds, where every capture of the view draws it.
    override package var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: SlackFocus.halo, left: SlackFocus.halo, bottom: SlackFocus.halo, right: SlackFocus.halo)
    }

    /// The widest item's title, the insets and the chevron.
    override package var intrinsicContentSize: NSSize {
        /// The title's attributes.
        let attributes = Self.attributes(contrast: contrast)
        /// The widest item's title.
        let widest = itemTitles.map { NSAttributedString(string: $0, attributes: attributes).size().width }.max() ?? 0
        return NSSize(width: (widest + 3 * Self.inset + Self.chevron.pointSize).rounded(.up), height: Self.height)
    }

    /// Whether the select draws the focus look: it has keyboard focus, or a render shows the look.
    package private(set) var isFocused = false

    /// Takes focus and draws the focus look.
    override package func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        isFocused = took
        needsDisplay = true
        return took
    }

    /// Gives focus up and drops the focus look.
    override package func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave {
            isFocused = false
        }
        needsDisplay = true
        return gave
    }

    /// Draws the select as focused without taking focus, so a render shows the look a person sees while it has focus.
    package func showFocusLook(_ focused: Bool) {
        isFocused = focused
        needsDisplay = true
    }



    /// The box, the chosen title and the chevron, in place of the system's pop-up.
    override package func draw(_ dirtyRect: NSRect) {
        let focused = isFocused
        let halo = SlackFocus.halo
        let frame = bounds.insetBy(dx: halo, dy: halo)
        if focused {
            let ring = NSBezierPath(roundedRect: bounds, xRadius: Self.radius + halo, yRadius: Self.radius + halo)
            ring.append(NSBezierPath(roundedRect: frame, xRadius: Self.radius, yRadius: Self.radius))
            ring.windingRule = .evenOdd
            FabricColor.color(.fixed(.link), contrast: contrast).withAlphaComponent(SlackFocus.haloOpacity).setFill()
            ring.fill()
        }
        let box = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        FabricColor.color(.fixed(.cardBackground), contrast: contrast).setFill()
        box.fill()
        FabricColor.color(.fixed(focused ? .link : .controlEdge), contrast: contrast).setStroke()
        box.lineWidth = 1
        box.stroke()
        let title = NSAttributedString(string: titleOfSelectedItem ?? "", attributes: Self.attributes(contrast: contrast, enabled: isEnabled))
        let size = title.size()
        let chevronSide = Self.chevron.pointSize
        let room = frame.width - 3 * Self.inset - chevronSide
        title.draw(
            with: NSRect(x: frame.minX + Self.inset, y: frame.minY + (frame.height - size.height) / 2, width: max(0, room), height: size.height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let glyph = FabricSymbol.image(Self.chevron) {
            let tinted = NSImage(size: glyph.size, flipped: false) { rect in
                glyph.draw(in: rect)
                FabricColor.color(.fixed(.bodyText), contrast: self.contrast).set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let origin = NSPoint(x: frame.maxX - Self.inset - glyph.size.width, y: frame.minY + (frame.height - glyph.size.height) / 2)
            tinted.draw(in: NSRect(origin: origin, size: glyph.size), from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
        }
    }

    /// The title's attributes: `prefsBody` in `bodyText`, one line.
    static func attributes(contrast: ContrastSetting, enabled: Bool = true) -> [NSAttributedString.Key: Any] {
        var attributes = FabricFont.attributes(.prefsBody)
        attributes[.paragraphStyle] = nil
        attributes[.foregroundColor] = FabricColor.color(.fixed(enabled ? .bodyText : .disabledGlyph), contrast: contrast)
        return attributes
    }
}

/// Slack's input chrome (C69, `preferences/003`'s keyword field): 36 pt tall, radius 8, a 1 pt `controlEdge` on
/// `cardBackground`, the text in 15 pt `prefsBody` 12 pt in; focused, Slack's focus look (`SlackFocus`: a 1 pt `link`
/// edge in a 4 pt halo of `link` at 30%), never the system's focus ring.
package struct PrefsFieldChrome: ViewModifier {
    /// Whether the field has focus.
    let focused: Bool
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The field's height.
    package static let height: CGFloat = 36
    /// The text's inset.
    package static let inset: CGFloat = 12
    /// The radius.
    package static let radius: CGFloat = 8
    /// The focus halo's width.
    package static var halo: CGFloat { SlackFocus.halo }

    /// The chrome around `content`.
    package func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .circular)
        content.textFieldStyle(.plain).focusEffectDisabled().font(Font(FabricFont.font(.prefsBody)))
            .foregroundStyle(colour(.bodyText))
            .padding(.horizontal, Self.inset).frame(height: Self.height)
            .background(shape.fill(colour(.cardBackground)))
            .overlay(shape.strokeBorder(colour(focused ? .link : .controlEdge), lineWidth: 1))
            .background(
                RoundedRectangle(cornerRadius: Self.radius + Self.halo, style: .circular).fill(colour(.link).opacity(focused ? SlackFocus.haloOpacity : 0))
                    .padding(-Self.halo))
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// Slack's input chrome on any view (C69).
extension View {
    /// Slack's input chrome around a text or secure field, focused or not (C69).
    package func prefsField(focused: Bool) -> some View {
        modifier(PrefsFieldChrome(focused: focused))
    }
}

/// A checkbox in Slack's look for a sheet or card that is not a Preferences row: the mark and its title.
package struct PrefsCheckbox: View {
    /// The title.
    let title: String
    /// The value.
    @Binding var isOn: Bool
    /// Whether an enclosing view disabled it.
    @Environment(\.isEnabled) private var isEnabled

    /// A checkbox titled `title`.
    package init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    /// The checkbox.
    package var body: some View {
        PrefsChoiceLine(
            kind: .checkbox, title: title, help: nil, isOn: isOn, titleColour: PrefsCheckboxRow.titleColour(enabled: isEnabled),
            helpColour: PrefsCheckboxRow.helpColour(enabled: isEnabled)
        ) { isOn.toggle() }
    }
}

/// A `Toggle` drawn as Slack's checkbox (C69) when its title is a view rather than a string (a link, say): Slack's
/// 13 pt mark, then the label 13 pt after it, the mark centred on the label's first line. The mark is the same
/// `PrefsChoiceButton` as every other checkbox, so VoiceOver reads a checkbox named `accessibilityTitle`.
package struct PrefsCheckboxToggleStyle: ToggleStyle {
    /// What VoiceOver reads for the mark.
    let accessibilityTitle: String

    /// The style for a toggle VoiceOver names `accessibilityTitle`.
    package init(accessibilityTitle: String) {
        self.accessibilityTitle = accessibilityTitle
    }

    /// The mark and the label.
    package func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: PrefsChoiceMark.gap) {
            PrefsChoiceButton(kind: .checkbox, title: accessibilityTitle, isOn: configuration.isOn) { configuration.isOn.toggle() }
                .frame(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side).padding(.top, PrefsChoiceMark.top)
            configuration.label.padding(.vertical, PrefsChoiceLine.halfLeading)
        }
    }
}

/// A text field in Slack's input chrome that tracks its own focus (C69).
package struct PrefsTextInput: View {
    /// The placeholder and accessibility label.
    let label: String
    /// The text.
    @Binding var text: String
    /// Whether the field has focus.
    @FocusState private var focused: Bool

    /// A field for `text`, labelled `label`.
    package init(_ label: String, text: Binding<String>) {
        self.label = label
        _text = text
    }

    /// The field: AppKit's text field inside Slack's chrome (`PrefsTextField`), since SwiftUI's `TextField` never hands
    /// a value an assistive application sets (a password manager's fill, VoiceOver, Voice Control) to its binding.
    package var body: some View {
        PrefsTextField(label: label, placeholder: label, text: $text, focused: $focused).prefsField(focused: focused)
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
    /// Whether the field has focus.
    @FocusState private var focused: Bool

    /// A field for `text`, labelled `label`.
    package init(_ label: String, text: Binding<String>) {
        self.label = label
        _text = text
    }

    /// The field.
    package var body: some View {
        PrefsSecureField(label: label, text: $text, content: nil, limit: nil, focused: $focused, secure: false).prefsField(focused: focused)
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
    /// Whether the area has focus.
    @FocusState private var focused: Bool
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
    package static let sideInset: CGFloat = 12
    /// The text's inset at the top and bottom: Lato's 18 pt line at 15 pt in a 44 pt area.
    package static let verticalInset: CGFloat = 13

    /// The area.
    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: PrefsFieldChrome.radius, style: .circular)
        PrefsTextField(label: label, placeholder: label, text: $text, focused: $focused, lines: lines...maxLines, submit: commit)
            .padding(.horizontal, Self.sideInset).padding(.vertical, Self.verticalInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(colour(.cardBackground)))
            .overlay(shape.strokeBorder(colour(focused ? .link : .controlEdge), lineWidth: 1))
            .background(
                RoundedRectangle(cornerRadius: PrefsFieldChrome.radius + SlackFocus.halo, style: .circular)
                    .fill(colour(.link).opacity(focused ? SlackFocus.haloOpacity : 0)).padding(-SlackFocus.halo))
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
    /// Whether the field has focus.
    @FocusState private var focused: Bool

    /// A secure field for `text`, labelled `label`, taking at most `limit`.
    package init(_ label: String, text: Binding<String>, content: NSTextContentType? = nil, limit: EntryLimit? = nil) {
        self.label = label
        _text = text
        self.content = content
        self.limit = limit
    }

    /// The field: AppKit's secure field inside Slack's chrome, since SwiftUI's `SecureField` never hands a value set
    /// through Accessibility (a password manager's fill, Voice Control, the acceptance runner) to its binding, which
    /// left a sheet's Continue disabled with the password filled in.
    package var body: some View {
        PrefsSecureField(label: label, text: $text, content: content, limit: limit, focused: $focused).prefsField(focused: focused)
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
    var focused: FocusState<Bool>.Binding

    /// Whether the text shows as bullets; false draws it in the clear, in the chrome's body font.
    var secure = true

    /// The field.
    func makeNSView(context: Context) -> NSTextField {
        let field: NSTextField
        if secure {
            let secret = AccessibleSecureField()
            secret.entryLimit = limit
            secret.font = Self.secretFont
            field = secret
        } else {
            field = AccessibleTextField()
            field.font = FabricFont.font(.prefsBody)
        }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = FabricColor.color(.bodyText)
        field.contentType = content
        field.cell?.isScrollable = true
        field.setVoiceOverLabel(label)
        field.delegate = context.coordinator
        field.stringValue = text
        return field
    }

    /// Follows `text` when the sheet changes it (a cleared field after a failure).
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    /// The field's delegate, which hands its edits to `text`.
    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    /// Hands the field's edits and editing state to the SwiftUI side.
    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        /// The representable, kept current by `updateNSView`.
        var parent: PrefsSecureField

        /// A delegate for `parent`.
        init(_ parent: PrefsSecureField) {
            self.parent = parent
        }

        /// A typed or Accessibility-set change.
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else {
                return
            }
            parent.text = field.stringValue
            if field.stringValue.isEmpty {
                Log.ui.debug("secure field: the form heard a change, now empty")
            } else {
                Log.ui.debug("secure field: the form heard a change, not empty")
            }
        }

        /// The edit began.
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focused.wrappedValue = true
        }

        /// The edit ended.
        func controlTextDidEndEditing(_ notification: Notification) {
            parent.focused.wrappedValue = false
        }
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
    let focused: FocusState<Bool>.Binding?
    /// Whether the field takes the keyboard focus once it is shown (a sheet's one field).
    let takesFocus: Bool
    /// The lines a wrapping field shows; nil for one line.
    let lines: ClosedRange<Int>?
    /// What Return does; nil leaves Return to the field.
    let submit: (() -> Void)?
    /// What Escape does; nil leaves Escape to the window.
    let exit: (() -> Void)?

    /// A field for `text`, read as `label`, showing `placeholder` while empty.
    package init(
        label: String, placeholder: String, text: Binding<String>, focused: FocusState<Bool>.Binding? = nil, takesFocus: Bool = false,
        lines: ClosedRange<Int>? = nil, submit: (() -> Void)? = nil, exit: (() -> Void)? = nil
    ) {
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

    /// The field: a one-line field draws its resting text on the field editor's line (`SetupTextInput`), so a click
    /// moves neither the text nor the placeholder (the centring of 3.22.2); a wrapping one is a plain field.
    package func makeNSView(context: Context) -> AccessibleTextField {
        let field: AccessibleTextField
        if takesFocus {
            field = InitiallyFocusedPrefsField()
        } else {
            field = lines == nil ? SetupTextInput() : AccessibleTextField()
        }
        field.stringValue = text
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.font
        field.textColor = FabricColor.color(.bodyText)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.font: Self.font, .foregroundColor: FabricColor.color(.placeholder)])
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
        field.setVoiceOverLabel(label)
        field.delegate = context.coordinator
        // The field's action is its Return: an assistive tool that confirms the field, or anything that sends the action
        // while it is edited, saves as Return does. Ending the edit sends nothing: leaving the field keeps the draft.
        field.target = context.coordinator
        field.action = #selector(Coordinator.confirmed(_:))
        field.cell?.sendsActionOnEndEditing = false
        return field
    }

    /// Follows `text` when the form changes it (a revert, a cleared field) and the environment's enabled state.
    package func updateNSView(_ field: AccessibleTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        field.isEnabled = context.environment.isEnabled
    }

    /// A wrapping field's height: its text's lines within `lines`; one line's for a single-line field.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView field: AccessibleTextField, context: Context) -> CGSize? {
        let width = proposal.width ?? field.intrinsicContentSize.width
        let line = NSLayoutManager().defaultLineHeight(for: Self.font).rounded(.up)
        guard let lines, let cell = field.cell else {
            return CGSize(width: width, height: line)
        }
        let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(width, 1), height: .greatestFiniteMagnitude)).height
        let shown = min(max((needed / line).rounded(.up), CGFloat(lines.lowerBound)), CGFloat(lines.upperBound))
        return CGSize(width: width, height: shown * line)
    }

    /// The field's delegate, which hands its edits, editing state, Return and Escape to the SwiftUI side.
    package func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    /// Hands the field's edits and editing state to the SwiftUI side.
    @MainActor
    package final class Coordinator: NSObject, NSTextFieldDelegate {
        /// The representable, kept current by `updateNSView`.
        var parent: PrefsTextField

        /// A delegate for `parent`.
        init(_ parent: PrefsTextField) {
            self.parent = parent
        }

        /// A typed change, or text an assistive application set or inserted.
        package func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else {
                return
            }
            parent.text = field.stringValue
        }

        /// The edit began.
        package func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focused?.wrappedValue = true
        }

        /// The edit ended.
        package func controlTextDidEndEditing(_ notification: Notification) {
            parent.focused?.wrappedValue = false
        }

        /// The field's action (an Accessibility confirm, a sent action): what Return does.
        @objc package func confirmed(_ sender: Any?) {
            parent.submit?()
        }

        /// Return runs `submit` and Escape `exit`, where the field has them; anything else is the field's.
        package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                guard let submit = parent.submit else {
                    return false
                }
                submit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                guard let exit = parent.exit else {
                    return false
                }
                exit()
                return true
            default:
                return false
            }
        }
    }
}

/// The one-line field in a Settings sheet that has a single entry. It takes focus when the sheet's content is hosted.
private final class InitiallyFocusedPrefsField: SetupTextInput {
    /// Focuses the field once it has a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        FormKit.window(of: self)?.makeFirstResponder(self)
    }
}

/// A Settings sheet in Slack's dialog idiom (`channel-management/005`, `010`, `033`): Slack's opaque dialog surface
/// (`cardBackground`, #1A1D21 in dark), 520 pt wide, 28 pt in at the sides and 24 pt at the top and bottom, the title in
/// 22/28 Black with the close × at the top trailing corner (`xmark` 15 pt Medium in `metaText` on a 28 pt target, its
/// trailing edge 22 pt in, centred on the title; a `PrefsPlainButtonStyle` plate on hover, as Slack's chip in
/// `preferences/025`), 20 pt to the body, and the footer's buttons trailing, 12 pt apart,
/// 24 pt under the body: Slack's 36 pt bordered button, then its green primary. It ignores the safe area, so the title
/// sits 24 pt under the sheet's top in a window with a titlebar as in a sheet.
package struct PrefsSheet<Body: View, Footer: View>: View {
    /// The title.
    let title: String
    /// The close ×'s action: the sheet's cancel.
    let close: () -> Void
    /// The body.
    let content: Body
    /// The footer's buttons.
    let footer: Footer
    /// A button at the footer's leading edge (Resend Code), when the sheet has one.
    let leading: AnyView?
    /// The sheet's width.
    let width: CGFloat
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// A sheet titled `title`, `width` wide, whose close × runs `close`, with `leading` at the footer's leading edge.
    package init(
        _ title: String, width: CGFloat = PrefsSheetWidth.dialog, leading: AnyView? = nil, close: @escaping () -> Void, @ViewBuilder content: () -> Body,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.width = width
        self.leading = leading
        self.close = close
        self.content = content()
        self.footer = footer()
    }

    /// The sheet's default width (Slack's dialog).
    package static var width: CGFloat { PrefsSheetWidth.dialog }
    /// The close ×.
    package static var closeSymbol: SymbolUse { SymbolUse(.xmark, 15, .medium) }
    /// The close ×'s target side.
    package static var closeTarget: CGFloat { 28 }
    /// The close ×'s trailing inset.
    package static var closeInset: CGFloat { 22 }
    /// The sheet's leading and trailing padding, as every other sheet's (`FormSheet`).
    package static var sides: CGFloat { 24 }

    /// The sheet.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                PrefsText(title, role: .sheetTitle, colour: .fixed(.bodyText)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(nsImage: FabricSymbol.image(Self.closeSymbol) ?? NSImage()).renderingMode(.template)
                        .foregroundStyle(colour(.metaText)).frame(width: Self.closeTarget, height: Self.closeTarget).contentShape(Rectangle())
                }
                .buttonStyle(PrefsPlainButtonStyle()).accessibilityLabel(PrefsSheetCopy.close).help(PrefsSheetCopy.close)
                .padding(.trailing, Self.closeInset - Self.sides)
            }
            VStack(alignment: .leading, spacing: 12) { content }.padding(.top, 20)
            HStack(spacing: 12) {
                if let leading {
                    leading
                }
                Spacer(minLength: 0)
                footer
            }
            .padding(.top, 24)
        }
        .padding(.horizontal, Self.sides).padding(.vertical, 24).frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(colour(.cardBackground))
        .ignoresSafeArea()
        // SwiftUI hosts the sheet in a window AppKit leaves unnamed: the title names it for VoiceOver.
        .sheetName(title)
    }

    /// `role` in the display options' contrast.
    private func colour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }
}

/// The widths of `PrefsSheet`.
nonisolated package enum PrefsSheetWidth {
    /// Slack's dialog.
    package static let dialog: CGFloat = 520
}

/// The words of `PrefsSheet`.
nonisolated package enum PrefsSheetCopy {
    /// The close ×'s label and tooltip.
    package static let close = "Close"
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
                PrefsHoverRegion(enabled: isEnabled) { over, holder in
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

/// The area a Settings view hears the pointer in: an AppKit view over it with one tracking area (enters, exits and
/// moves over its visible bounds), telling only changes of whether the point the last event carried lies in its bounds.
/// It takes no click and is no element for assistive tools, so the view under it keeps both.
private struct PrefsHoverRegion: NSViewRepresentable {
    /// Whether the view under the region takes a click: a disabled one is never hovered.
    let enabled: Bool
    /// Hears whether the pointer is over the enabled view, and which region says so.
    let changed: (Bool, AnyObject) -> Void

    /// The region's view, hearing the pointer for the view under it.
    func makeNSView(context: Context) -> PrefsHoverView {
        let view = PrefsHoverView()
        view.changed = changed
        view.enabled = enabled
        return view
    }

    /// The view under the region changed: the region tells the new listener and enabled state.
    func updateNSView(_ view: PrefsHoverView, context: Context) {
        view.changed = changed
        view.enabled = enabled
    }
}

/// The AppKit side of `PrefsHoverRegion`.
final class PrefsHoverView: NSView {
    /// Hears whether the pointer is over the enabled view, and this region.
    var changed: (Bool, AnyObject) -> Void = { _, _ in }
    /// Whether the view under the region takes a click; turning it off drops the hover.
    var enabled = true {
        didSet {
            if !enabled {
                set(false)
            }
        }
    }
    /// Whether the pointer is over the enabled view now, as last told.
    private(set) var inside = false
    /// The tracking area installed.
    private var tracking: NSTrackingArea?

    /// A region that takes no click and is no assistive element.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Clicks go to the view under the region.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// One area over the visible bounds, with enters, exits and moves while the app is active.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came into the region's area: inside where the event's point lies in the bounds.
    override func mouseEntered(with event: NSEvent) {
        follow(event)
    }

    /// The pointer moved in the area: inside where the event's point lies in the bounds.
    override func mouseMoved(with event: NSEvent) {
        follow(event)
    }

    /// The pointer left the area.
    override func mouseExited(with event: NSEvent) {
        set(false)
    }

    /// A region taken out of its window has no pointer over it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if FormKit.window(of: self) == nil {
            set(false)
        }
    }

    /// Inside where the point `event` carries lies in the bounds and the view is enabled.
    private func follow(_ event: NSEvent) {
        set(enabled && bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    /// Tells a change.
    private func set(_ now: Bool) {
        guard now != inside else {
            return
        }
        inside = now
        changed(now, self)
    }
}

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

/// A plain icon button of Settings (the window's and a sheet's close ×, a list card's remove ×; DESIGN 2.11, C67): no
/// fill at rest, `rowHover` on a radius-6 plate while the pointer is over it and that fill once more while it is pressed
/// (`ContentButtonLook`'s plain button), the pointing hand over it. The label sets the plate's size.
struct PrefsPlainButtonStyle: ButtonStyle {
    /// The plate's corner radius.
    static let radius: CGFloat = 6

    /// The button: its face in the state the pointer and the mouse put it in.
    func makeBody(configuration: Configuration) -> some View {
        PrefsStatefulButton(configuration: configuration) { state, contrast in
            Self.face(configuration.label, state: state, contrast: contrast)
        }
    }

    /// What a plain button showing `label` draws in `state`.
    static func face<Label: View>(_ label: Label, state: ContentButtonState, contrast: ContrastSetting) -> some View {
        label
            .background(RoundedRectangle(cornerRadius: radius, style: .circular).fill(fill(in: state, contrast: contrast)))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .circular))
    }

    /// The plate in `state`: clear at rest.
    static func fill(in state: ContentButtonState, contrast: ContrastSetting) -> Color {
        guard state != .rest else {
            return .clear
        }
        return Color(nsColor: PrefsButtonLook.colour(of: .plain, in: state, contrast: contrast))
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
        ContentButtonState(interaction: InteractionState(isHovered: hovered, isPressed: pressed))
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
}
