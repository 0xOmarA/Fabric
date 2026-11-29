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
        /// When it was sent, as the transcript writes it, beside the sender.
        package let time: String?
        /// The sender's picture, drawn 36 pt at the row's leading edge as the transcript's rows draw theirs.
        package let portrait: NSView?

        /// A recent message with its display and accessibility text; with a picture or a time, it is drawn as a
        /// transcript row (C-101): the picture, the sender and time on the first line, the body under them.
        package init(sender: String, body: String, spoken: String, time: String? = nil, portrait: NSView? = nil) {
            self.sender = sender
            self.body = body
            self.spoken = spoken
            self.time = time
            self.portrait = portrait
        }
    }

    /// The side of a row's sender picture.
    package static let portraitSide: CGFloat = 36
    /// The space between the picture and the row's words.
    package static let portraitGap: CGFloat = 8
    /// The space between the sender's line and the body.
    package static let nameGap: CGFloat = 2
    /// The type size of a row's time.
    package static let timeSize: CGFloat = 12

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

    /// Each message's ordinary text and its stable noninteractive label: the sender's line, and the body under it in a
    /// transcript row (nil where the sender and body share one line).
    private let rows: [(message: Message, label: NSTextField, body: NSTextField?)]
    /// Font for the sender.
    private let senderFont: NSFont
    /// Font for the body.
    private let bodyFont: NSFont
    /// Font for a row's time.
    private let timeFont: NSFont
    /// The appearance's subdued but readable sender and body inks.
    private let ink: (NSAppearance) -> (sender: NSColor, body: NSColor)

    /// Builds the preview list without exposing the transcript's hover, selection or actions.
    package init(
        _ messages: [Message], title: String, senderFont: NSFont, bodyFont: NSFont, timeFont: NSFont? = nil,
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
            guard message.portrait != nil || message.time != nil else {
                return (message, label, nil)
            }
            let body = NSTextField(wrappingLabelWithString: "")
            body.maximumNumberOfLines = 0
            body.isSelectable = false
            body.translatesAutoresizingMaskIntoConstraints = false
            body.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return (message, label, body)
        }
        self.senderFont = senderFont
        self.bodyFont = bodyFont
        self.timeFont = timeFont ?? bodyFont
        self.ink = ink
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .vertical
        alignment = .leading
        spacing = Self.gap
        for row in rows {
            addArrangedSubview(row.body.map { Self.transcriptRow(row.message, name: row.label, body: $0) } ?? row.label)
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

    /// A transcript row: the sender's picture at the leading edge, top-aligned, and beside it the sender's line over
    /// the body; one element to VoiceOver, reading the message's spoken line.
    private static func transcriptRow(_ message: Message, name: NSTextField, body: NSTextField) -> NSView {
        let words = NSStackView(views: [name, body])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = nameGap
        words.translatesAutoresizingMaskIntoConstraints = false
        let row = NSStackView(views: message.portrait.map { [$0, words] } ?? [words])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = portraitGap
        row.translatesAutoresizingMaskIntoConstraints = false
        if let portrait = message.portrait {
            portrait.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                portrait.widthAnchor.constraint(equalToConstant: portraitSide),
                portrait.heightAnchor.constraint(equalToConstant: portraitSide),
            ])
            portrait.setAccessibilityElement(false)
        }
        name.setAccessibilityElement(false)
        body.setAccessibilityElement(false)
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.staticText)
        row.setAccessibilityLabel(message.spoken)
        return row
    }

    /// Composes each sender and body using the active readable inks.
    private func updateInk() {
        let inks = ink(effectiveAppearance)
        for (message, label, body) in rows {
            let text = NSMutableAttributedString(
                string: message.sender, attributes: [.font: senderFont, .foregroundColor: inks.sender])
            guard let body else {
                text.append(NSAttributedString(string: "  " + message.body, attributes: [.font: bodyFont, .foregroundColor: inks.body]))
                label.attributedStringValue = text
                continue
            }
            if let time = message.time {
                text.append(NSAttributedString(string: "  " + time, attributes: [.font: timeFont, .foregroundColor: inks.body]))
            }
            label.attributedStringValue = text
            body.attributedStringValue = NSAttributedString(string: message.body, attributes: [.font: bodyFont, .foregroundColor: inks.body])
        }
    }
}
