package import AppKit

/// The geometry of a room's Settings cards, supplied by the shared details tokens.
package struct RoomSettingsRowMetrics {
    /// A compact row's height.
    package let row: CGFloat
    /// The title and value line pitch.
    package let line: CGFloat
    /// The minimum height of the title followed by its value.
    package let labelMinimum: CGFloat
    /// The leading and trailing card insets.
    package let inset: CGFloat
    /// The top and bottom text insets.
    package let padding: CGFloat

    /// Uses the dimensions of the enclosing room details card.
    package init(row: CGFloat, line: CGFloat, labelMinimum: CGFloat, inset: CGFloat, padding: CGFloat) {
        self.row = row
        self.line = line
        self.labelMinimum = labelMinimum
        self.inset = inset
        self.padding = padding
    }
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
    case toggle(title: NSView, sentence: NSView, checkbox: NSButton, markInset: CGFloat, sentenceIndent: CGFloat, capCentre: CGFloat)
    /// One action with an optional leading symbol.
    case action(button: NSButton, glyph: NSView?)
    /// A wrapped informational sentence.
    case note(NSView)
    /// A notice or progress line with enough height for its controls.
    case status(NSView)
}

/// A room's Settings row and the appearance it shares with its action.
package final class RoomSettingsRowView: NSView {
    /// The trailing Edit or Copy action's space from the value.
    private static let actionGap: CGFloat = 12
    /// The toggle sentence's lower inset.
    private static let toggleBottom: CGFloat = 20
    /// The symbol's centre in an action row.
    private static let glyphCentre: CGFloat = 10.5
    /// The action label's offset after its symbol.
    private static let glyphLead: CGFloat = 33

    /// The row's current resting, hovered or held state.
    private var face = ButtonFaceState.rest
    /// The corresponding shared card roles.
    private let tint: (NSAppearance, ButtonFaceState) -> NSColor?
    /// The geometry supplied by the details placement.
    private let metrics: RoomSettingsRowMetrics

    /// Installs a setting's label, value and action in the appropriate layout.
    package init(
        _ content: RoomSettingsRowContent, metrics: RoomSettingsRowMetrics,
        tint: @escaping (NSAppearance, ButtonFaceState) -> NSColor?
    ) {
        self.metrics = metrics
        self.tint = tint
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        switch content {
        case .value(let title, let value, let help, let action, let summary):
            installValue(title: title, value: value, help: help, action: action)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(summary)
        case .pair(let title, let value, let summary, let help):
            AppKitSettingsValueLayout.install(in: self, title: title, trailing: value, inset: metrics.inset)
            Self.hideDuplicatedText(title)
            Self.hideDuplicatedText(value)
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel(summary)
            toolTip = help
        case .heading(let title, let action):
            AppKitSettingsValueLayout.install(in: self, title: title, trailing: action, inset: metrics.inset)
        case .toggle(let title, let sentence, let checkbox, let markInset, let sentenceIndent, let capCentre):
            installToggle(title: title, sentence: sentence, checkbox: checkbox, markInset: markInset, sentenceIndent: sentenceIndent, capCentre: capCentre)
        case .action(let button, let glyph):
            installAction(button, glyph: glyph)
        case .note(let words):
            installNote(words)
        case .status(let words):
            installNote(words)
            NSLayoutConstraint.activate([
                words.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: metrics.padding / 2),
                words.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -metrics.padding / 2),
            ])
        }
    }

    /// Rows are built from the current room's display data.
    package required init?(coder: NSCoder) { nil }

    /// Reports the visual state of the native row action.
    package func show(_ look: ButtonFaceState) {
        guard face != look else { return }
        face = look
        wantsLayer = true
        applyTint()
    }

    /// Re-resolves the current action tint in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if face != .rest {
            applyTint()
        }
    }

    /// Keeps the card's continuous background while showing the action's pressed and hovered colors.
    private func applyTint() {
        layer?.backgroundColor = tint(effectiveAppearance, face)?.cgColor
    }

    /// Holds one native label on the measured title-and-value line.
    private func line(_ content: NSView) -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        line.addSubview(content)
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(greaterThanOrEqualToConstant: metrics.line),
            content.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: line.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor),
        ])
        return line
    }

    /// Wraps the value and help under their title with an independent trailing action.
    private func installValue(title: NSView, value: NSView, help: NSView?, action: NSButton?) {
        let text = AppKitFormLayout.column([line(title), line(value)] + [help].compactMap { $0 }, spacing: 0)
        addSubview(text)
        Self.hideDuplicatedText(text)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: metrics.labelMinimum),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.inset),
            text.topAnchor.constraint(equalTo: topAnchor, constant: metrics.padding),
            text.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -metrics.padding),
        ])
        if let action {
            addSubview(action)
            NSLayoutConstraint.activate([
                action.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -metrics.inset),
                action.centerYAnchor.constraint(equalTo: title.centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -Self.actionGap),
            ])
        } else {
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -metrics.inset).isActive = true
        }
    }

    /// A value row speaks its summary once while its action remains separately available.
    private static func hideDuplicatedText(_ text: NSView) {
        text.setAccessibilityElement(false)
        (text as? NSControl)?.cell?.setAccessibilityElement(false)
        text.subviews.forEach(hideDuplicatedText)
    }

    /// Aligns the checkbox with the first line of its explanatory sentence.
    private func installToggle(
        title: NSView, sentence: NSView, checkbox: NSButton, markInset: CGFloat, sentenceIndent: CGFloat, capCentre: CGFloat
    ) {
        let titleLine = line(title)
        let firstLine = line(sentence)
        [titleLine, checkbox, firstLine].forEach(addSubview)
        let side = ChoiceMarkVariant.details.side
        NSLayoutConstraint.activate([
            titleLine.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.inset),
            titleLine.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -metrics.inset),
            titleLine.topAnchor.constraint(equalTo: topAnchor, constant: metrics.padding),
            checkbox.leadingAnchor.constraint(equalTo: titleLine.leadingAnchor, constant: markInset),
            checkbox.widthAnchor.constraint(equalToConstant: side),
            checkbox.heightAnchor.constraint(equalToConstant: side),
            checkbox.centerYAnchor.constraint(equalTo: sentence.firstBaselineAnchor, constant: -capCentre),
            firstLine.leadingAnchor.constraint(equalTo: checkbox.leadingAnchor, constant: sentenceIndent),
            firstLine.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -metrics.inset),
            firstLine.topAnchor.constraint(equalTo: titleLine.bottomAnchor),
            firstLine.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.toggleBottom),
        ])
    }

    /// Places a room action beside its optional glyph.
    private func installAction(_ button: NSButton, glyph: NSView?) {
        addSubview(button)
        if let glyph {
            addSubview(glyph)
            NSLayoutConstraint.activate([
                glyph.centerXAnchor.constraint(equalTo: leadingAnchor, constant: metrics.inset + Self.glyphCentre),
                glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: metrics.row),
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.inset + (glyph == nil ? 0 : Self.glyphLead)),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// Keeps a stand-alone explanation at least one compact row tall.
    private func installNote(_ words: NSView) {
        words.translatesAutoresizingMaskIntoConstraints = false
        addSubview(words)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: metrics.row),
            words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: metrics.inset),
            words.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -metrics.inset),
            words.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

/// The arrangement of the Room Settings cards, including their separators and read-only note.
package enum RoomSettingsCardLayout {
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
        in card: AppKitFormSurface, rows: [NSView], note: NSView?, separator: () -> NSView,
        edge: CGFloat, metrics: RoomSettingsRowMetrics
    ) {
        card.layer?.masksToBounds = true
        let content = AppKitFormLayout.column([], spacing: 0)
        for (index, row) in rows.enumerated() {
            if index > 0 {
                content.addArrangedSubview(separator())
            }
            content.addArrangedSubview(row)
        }
        if let note {
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            note.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(note)
            NSLayoutConstraint.activate([
                note.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: metrics.inset),
                note.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -metrics.inset),
                note.topAnchor.constraint(equalTo: holder.topAnchor),
                note.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -metrics.padding),
            ])
            content.addArrangedSubview(holder)
        }
        card.addSubview(content)
        NSLayoutConstraint.activate(content.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: content.widthAnchor) })
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: edge),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -edge),
        ])
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
    }
}
