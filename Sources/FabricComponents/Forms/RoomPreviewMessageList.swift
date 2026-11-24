package import AppKit

/// Read-only recent messages beneath the room intro (DESIGN.md 3.15.8).
package final class RoomPreviewMessageList: NSStackView {
    /// A sender and body displayed as one accessible line.
    package struct Message {
        /// Name of the sender.
        package let sender: String
        /// Message body.
        package let body: String
        /// The full description read by assistive technology.
        package let spoken: String

        /// A recent message with its display and accessibility text.
        package init(sender: String, body: String, spoken: String) {
            self.sender = sender
            self.body = body
            self.spoken = spoken
        }
    }

    /// The contrast floor for message text in DESIGN §2.6.12.
    package static let minimumContrast: CGFloat = 7
    /// The highest relative luminance treated as a dark preview plate.
    package static let darkPlateMaximumLuminance: CGFloat = 0.18
    /// The preview text's subdued light-card ink.
    package static let lightOpacity: CGFloat = 0.75
    /// The preview text's subdued dark-card ink.
    package static let darkOpacity: CGFloat = 0.78

    /// The sender type size in the room preview.
    package static let senderSize: CGFloat = 13
    /// The gap between recent message lines.
    private static let gap: CGFloat = 8

    /// Each message's ordinary text and its stable noninteractive label.
    private let rows: [(message: Message, label: NSTextField)]
    /// Font for the sender.
    private let senderFont: NSFont
    /// Font for the body.
    private let bodyFont: NSFont
    /// The appearance's subdued but readable sender and body inks.
    private let ink: (NSAppearance) -> (sender: NSColor, body: NSColor)

    /// Builds the preview list without exposing the transcript's hover, selection or actions.
    package init(
        _ messages: [Message], title: String, senderFont: NSFont, bodyFont: NSFont,
        ink: @escaping (NSAppearance) -> (sender: NSColor, body: NSColor)
    ) {
        rows = messages.map { message in
            let label = NSTextField(wrappingLabelWithString: "")
            label.maximumNumberOfLines = 0
            label.isSelectable = false
            label.setAccessibilityLabel(message.spoken)
            label.cell?.setAccessibilityLabel(message.spoken)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return (message, label)
        }
        self.senderFont = senderFont
        self.bodyFont = bodyFont
        self.ink = ink
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .vertical
        alignment = .leading
        spacing = Self.gap
        for row in rows {
            addArrangedSubview(row.label)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(title)
        updateInk()
    }

    /// Preview messages are built from the current room only.
    package required init?(coder: NSCoder) { nil }

    /// Re-resolves the message ink when light, dark or Increase Contrast changes.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInk()
    }

    /// Composes each sender and body using the active readable inks.
    private func updateInk() {
        let inks = ink(effectiveAppearance)
        for (message, label) in rows {
            let text = NSMutableAttributedString(
                string: message.sender, attributes: [.font: senderFont, .foregroundColor: inks.sender])
            text.append(NSAttributedString(string: "  " + message.body, attributes: [.font: bodyFont, .foregroundColor: inks.body]))
            label.attributedStringValue = text
        }
    }
}
