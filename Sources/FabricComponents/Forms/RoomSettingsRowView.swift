package import AppKit

/// A native link publishes its hover and press to the renderer that owns the row's background.
@MainActor
package protocol RoomSettingsRowAction: AnyObject {
    /// Receives the current link state.
    var onLook: (ButtonFaceState) -> Void { get set }
    /// The pointer is over the link's row, which underlines a link as Slack's row hover does.
    func showRowHover(_ on: Bool)
}

/// The visual arrangement of a room setting, with native controls supplied by its host.
package enum RoomSettingsRowContent {
    /// A title, current value, explanation and optional Edit or Copy action.
    case value(title: NSView, value: NSView, help: NSView?, action: NSButton?, summary: String)
    /// A compact aligned value and its complete spoken description.
    case pair(title: NSView, value: NSView, summary: String, help: String?)
    /// A standalone heading and its optional action.
    case heading(title: NSView, action: NSButton?)
    /// A label and checkbox whose explanation names the change.
    case toggle(title: NSView, sentence: NSView, checkbox: NSButton, capCentre: CGFloat)
    /// One action with an optional leading symbol.
    case action(button: NSButton, glyph: NSView?)
    /// A wrapped informational sentence.
    case note(NSView)
    /// A notice or progress line with enough height for its controls.
    case status(NSView)
}

/// A room's Settings row and the appearance it shares with its action; a row with an action lights and presses whole.
package final class RoomSettingsRowView: NSView {
    /// The link's own resting, hovered or held state.
    private var face = ButtonFaceState.rest
    /// Whether the pointer is over the row.
    private var rowHovered = false
    /// Whether a press began on the row's body.
    private var bodyPressed = false
    /// The row's action, which a click anywhere on the row presses.
    package private(set) weak var rowAction: NSButton?
    /// The corresponding shared card roles.
    private let tint: (NSAppearance, ButtonFaceState) -> NSColor?

    /// Installs a setting's label, value and action in the appropriate layout.
    init(
        _ content: RoomSettingsRowContent,
        tint: @escaping (NSAppearance, ButtonFaceState) -> NSColor?
    ) {
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        switch content {
        case .value(let title, let value, let help, let action, let summary):
            installValue(title: title, value: value, help: help, action: action)
            observe(action)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(summary)
        case .pair(let title, let value, let summary, let help):
            AppKitSettingsValueLayout.install(in: self, title: title, trailing: value)
            Self.hideDuplicatedText(title)
            Self.hideDuplicatedText(value)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(summary)
            toolTip = help
        case .heading(let title, let action):
            AppKitSettingsValueLayout.install(in: self, title: title, trailing: action)
            observe(action)
        case .toggle(let title, let sentence, let checkbox, let capCentre):
            installToggle(title: title, sentence: sentence, checkbox: checkbox, capCentre: capCentre)
            setAccessibilityElement(false)
        case .action(let button, let glyph):
            installAction(button, glyph: glyph)
            observe(button)
        case .note(let words), .status(let words):
            installNote(words)
        }
    }

    /// Rows are built from the current room's display data.
    required init?(coder: NSCoder) { nil }

    /// The button retains its native tracking while the renderer owns the row tint.
    private func observe(_ button: NSButton?) {
        guard let source = button as? any RoomSettingsRowAction else { return }
        rowAction = button
        source.onLook = { [weak self] state in self?.show(state) }
    }

    /// Reports the visual state of the native row action.
    private func show(_ look: ButtonFaceState) {
        guard face != look else { return }
        face = look
        wantsLayer = true
        applyTint()
    }

    /// Shows the row's hover, the link underlined with it.
    package func showRowHover(_ on: Bool) {
        guard let rowAction, on != rowHovered else { return }
        rowHovered = on
        (rowAction as? any RoomSettingsRowAction)?.showRowHover(on)
        wantsLayer = true
        applyTint()
    }

    /// The look shown: a press, else the row's or the link's hover.
    private var shownFace: ButtonFaceState {
        if face == .pressed || bodyPressed { return .pressed }
        return rowHovered || face == .hovered ? .hovered : .rest
    }

    /// A press on the row's body shows pressed until the mouse comes up.
    override package func mouseDown(with event: NSEvent) {
        guard let rowAction, rowAction.isEnabled else {
            super.mouseDown(with: event)
            return
        }
        bodyPressed = true
        wantsLayer = true
        applyTint()
    }

    /// The mouse came up over the row's body: its action is pressed.
    override package func mouseUp(with event: NSEvent) {
        guard let rowAction, bodyPressed else {
            super.mouseUp(with: event)
            return
        }
        bodyPressed = false
        applyTint()
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            rowAction.performClick(nil)
        }
    }

    /// Re-resolves the current action tint in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if shownFace != .rest {
            applyTint()
        }
    }

    /// Keeps the card's continuous background while showing the action's pressed and hovered colors.
    private func applyTint() {
        layer?.backgroundColor = tint(effectiveAppearance, shownFace)?.cgColor
    }

    /// Holds one native label on the measured title-and-value line.
    private func line(_ content: NSView) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(content)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: DetailsRowMetrics.rowLine),
            content.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor),
        ])
        return line
    }

    /// Wraps the value and help under their title with an independent trailing action.
    private func installValue(title: NSView, value: NSView, help: NSView?, action: NSButton?) {
        let guide = SurfaceInterior.roomSetting.installGuide(in: self)
        let text = AppKitFormLayout.column([line(title), line(value)] + [help].compactMap { $0 }, spacing: 0)
        addSubview(text)
        Self.hideDuplicatedText(text)
        let preferredTop = text.topAnchor.constraint(equalTo: guide.topAnchor)
        preferredTop.priority = .defaultHigh
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
            text.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
            preferredTop,
        ])
        if let action {
            addSubview(action)
            NSLayoutConstraint.activate([
                // Slack's Edit ends at the text edge, on a baseline 1 pt under the title's; the button's words sit 2 pt in.
                action.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: Self.actionTextInset),
                action.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
                action.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
                action.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor, constant: DetailsRowMetrics.linkBaselineDrop),
                text.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -DetailsRowMetrics.trailingGap),
            ])
        } else {
            text.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor).isActive = true
        }
    }

    /// How far a trailing action's words sit inside its frame.
    private static let actionTextInset: CGFloat = 2

    /// A value row speaks its summary once while its action remains separately available.
    private static func hideDuplicatedText(_ text: NSView) {
        text.setAccessibilityElement(false)
        (text as? NSControl)?.cell?.setAccessibilityElement(false)
        text.subviews.forEach(hideDuplicatedText)
    }

    /// Aligns the checkbox with the first line of its explanatory sentence.
    private func installToggle(
        title: NSView, sentence: NSView, checkbox: NSButton, capCentre: CGFloat
    ) {
        let titleLine = line(title)
        let firstLine = line(sentence)
        [titleLine, checkbox, firstLine].forEach(addSubview)
        let side = ChoiceMarkVariant.details.side
        NSLayoutConstraint.activate([
            titleLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DetailsRowMetrics.rowInset),
            titleLine.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DetailsRowMetrics.rowInset),
            titleLine.topAnchor.constraint(equalTo: topAnchor, constant: DetailsRowMetrics.labelRowPadding),
            checkbox.leadingAnchor.constraint(equalTo: titleLine.leadingAnchor),
            checkbox.widthAnchor.constraint(equalToConstant: side),
            checkbox.heightAnchor.constraint(equalToConstant: side),
            checkbox.centerYAnchor.constraint(equalTo: sentence.firstBaselineAnchor, constant: -capCentre),
            firstLine.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor, constant: DetailsChoiceMetrics.sentenceIndent),
            firstLine.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DetailsRowMetrics.rowInset),
            firstLine.topAnchor.constraint(equalTo: titleLine.bottomAnchor, constant: -DetailsRowMetrics.checkboxTextLift),
            firstLine.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DetailsRowMetrics.checkboxFoot - DetailsRowMetrics.checkboxTextLift),
        ])
    }

    /// Places a room action beside its optional glyph.
    private func installAction(_ button: NSButton, glyph: NSView?) {
        let guide = SurfaceInterior.roomEntry.installGuide(in: self)
        addSubview(button)
        if let glyph {
            addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.centerXAnchor.constraint(equalTo: guide.leadingAnchor, constant: DetailsRowMetrics.symbolCentre),
                glyph.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
                glyph.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
                glyph.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: glyph == nil ? 0 : DetailsRowMetrics.symbolText),
            button.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            button.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
            button.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
        ])
    }

    /// The longest line of feedback and its action participate in the card's fitted height.
    private func installNote(_ words: NSView) {
        let guide = SurfaceInterior.roomEntry.installGuide(in: self)
        words.translatesAutoresizingMaskIntoConstraints = false
        addSubview(words)
        NSLayoutConstraint.activate([
            words.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            words.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            words.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            words.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
            words.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
        ])
    }
}

/// The arrangement of the Room Settings cards, including their separators and read-only note.
package enum RoomSettingsCardLayout {
    /// Content of a card entry. Native row views are constructed inside the card.
    package enum Entry {
        /// A setting, explanation or action.
        case setting(RoomSettingsRowContent)
        /// A member's identity and independently actionable control.
        case person(user: String, variant: AppKitSettingsPersonLayout.Variant, portrait: NSView, words: NSView,
                    button: NSButton?, badge: NSView?, status: NSView?, spoken: String)
    }

    /// The marker offset before a room's value.
    package static let valueMarkGap: CGFloat = 5
    /// The leading mark beside a full-width action.
    package static let actionMarkSize: CGFloat = 17
    /// The type size of a compact explanatory row.
    package static let noteSize: CGFloat = 14

    /// Places a decorative glyph drawn by the existing room marker.
    package static func image(_ glyph: NSImage, ink: NSColor) -> NSImageView {
        let image = NSImageView(image: glyph)
        image.contentTintColor = ink
        return image
    }

    /// Aligns the rows and their divider within one rounded card.
    package static func install(
        in card: AppKitFormSurface, rows: [Entry], note: NSView?,
        tint: @escaping (NSAppearance, ButtonFaceState) -> NSColor?
    ) {
        card.layer?.masksToBounds = true
        let content = AppKitFormLayout.column([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = AppKitFormSurface(radius: 0) { [weak card] appearance in
                    (card?.colours(appearance).edge, nil, nil)
                }
                separator.heightAnchor.constraint(equalToConstant: DetailsSectionMetrics.rule).isActive = true
                content.addArrangedSubview(separator)
            }
            switch row {
            case .setting(let setting):
                content.addArrangedSubview(RoomSettingsRowView(setting, tint: tint))
            case .person(let user, let variant, let portrait, let words, let button, let badge, let status, let spoken):
                content.addArrangedSubview(RoomSettingsMemberView(
                    user: user, variant: variant, portrait: portrait, words: words,
                    button: button, badge: badge, status: status, spoken: spoken))
            }
        }
        if let note {
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            note.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(note)
            NSLayoutConstraint.activate([
                note.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: DetailsRowMetrics.rowInset),
                note.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -DetailsRowMetrics.rowInset),
                note.topAnchor.constraint(equalTo: holder.topAnchor),
                note.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -DetailsRowMetrics.labelRowPadding),
            ])
            content.addArrangedSubview(holder)
        }
        card.addSubview(content)
        NSLayoutConstraint.activate(content.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: card.edgeWidth),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -card.edgeWidth),
        ])
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
    }
}
