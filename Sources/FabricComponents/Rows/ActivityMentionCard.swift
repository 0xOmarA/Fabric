package import AppKit

/// One message in All Unreads. The group header identifies the room.
package final class ActivityMentionCard: NSTableRowView {
    /// Used only for message rows. Section headers have separate views.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("mentions.row")

    /// AppKit hosts the row as a cell. Its separate target receives presses from VoiceOver.
    package let pressTarget = RowAccessibilityTarget()
    /// VoiceOver can focus the action without selecting this row.
    private var targetFocused = false

    /// The message card measures down from the top of its row.
    package override var isFlipped: Bool { true }

    /// Everything in the card is mirrored together.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { needsLayout = true }
    }

    /// Typography and text inks resolved by the caller from the same appearance as the card.
    package struct Style {
        /// The metadata line's font.
        let contextFont: NSFont
        let senderFont: NSFont
        let excerptFont: NSFont
        /// The metadata ink.
        let contextInk: NSColor
        let senderInk: NSColor
        let excerptInk: NSColor
        let ownMention: (ink: NSColor, fill: NSColor)?
        /// Background for an unknown sender.
        let unknownFill: NSColor?
        /// Fill, edge and state colours.
        let palette: ActivityCard.Palette

        /// The caller supplies the existing design roles.
        package init(contextFont: NSFont, senderFont: NSFont, excerptFont: NSFont,
                     contextInk: NSColor, senderInk: NSColor, excerptInk: NSColor, palette: ActivityCard.Palette,
                     unknownFill: NSColor? = nil, ownMention: (ink: NSColor, fill: NSColor)? = nil) {
            self.contextFont = contextFont
            self.senderFont = senderFont
            self.excerptFont = excerptFont
            self.contextInk = contextInk
            self.senderInk = senderInk
            self.excerptInk = excerptInk
            self.ownMention = ownMention
            self.palette = palette
            self.unknownFill = unknownFill
        }
    }

    /// The single rounded card surface shared with the virtualized Threads host.
    private lazy var background = ActivityCardSurface(palette: style.palette)
    private let timestamp = NSTextField(labelWithString: "")
    private let sender = NSTextField(labelWithString: "")
    private let excerpt = NSTextField(wrappingLabelWithString: "")
    /// The sender has no presence mark on an unread card.
    package let portrait = PersonPictureView(size: .avatar(ActivityCardGeometry.mentionPortraitSide))
    /// Resolves the window's appearance using the list's contrast setting.
    private let resolve: (NSAppearance, Bool) -> Style
    private var wide = false
    private var marks: [Range<Int>] = []
    /// Reuse the resolved fonts and colours as the table assigns new messages.
    private lazy var style = resolve(effectiveAppearance, wide)

    /// Creates a card with appearance-dependent text and paint.
    package init(style: @escaping (NSAppearance, Bool) -> Style) {
        resolve = style
        super.init(frame: .zero)
        excerpt.maximumNumberOfLines = ActivityCardGeometry.mentionPreviewLines
        excerpt.lineBreakMode = .byWordWrapping
        excerpt.cell?.truncatesLastVisibleLine = true
        addSubview(background)
        for label in [timestamp, sender, excerpt] {
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        timestamp.lineBreakMode = .byTruncatingTail
        timestamp.isHidden = true
        sender.lineBreakMode = .byTruncatingTail
        addSubview(portrait)
        identifier = Self.reuseIdentifier
        pressTarget.install(in: self)
        pressTarget.read = { [weak self] in self?.spokenLabel }
        pressTarget.focused = { [weak self] in self?.targetFocused ?? false }
        pressTarget.onFocus = { [weak self] in self?.targetFocused = $0 }
        applyStyle()
    }

    /// Created by the list or a gallery.
    package required init?(coder: NSCoder) { nil }

    /// Style changes apply to content that is already mounted.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        style = resolve(effectiveAppearance, wide)
        applyStyle()
        needsLayout = true
    }

    /// Mouse clicks and Return are handled by the table.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    package func show(time: String, sender: String, excerpt: String, mentions: [Range<Int>] = [],
                      picture: PersonPictureState, open: @escaping () -> Bool) {
        background.showSelection(isSelected, emphasized: isEmphasized)
        pressTarget.press = open
        timestamp.stringValue = time
        timestamp.isHidden = time.isEmpty
        self.sender.stringValue = sender
        self.marks = mentions
        setExcerpt(excerpt)
        portrait.show(picture)
        needsLayout = true
    }

    package var spokenLabel: String? {
        let parts = [sender, timestamp, excerpt].map(\.stringValue).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// The card surface paints selection, including the focused edge.
    package override var isSelected: Bool {
        didSet { background.showSelection(isSelected, emphasized: isEmphasized) }
    }

    /// Keep the edge in sync when the table gains or loses focus.
    package override var isEmphasized: Bool {
        didSet { background.showSelection(isSelected, emphasized: isEmphasized) }
    }

    /// Table selection must not add a second fill behind the rounded card.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// Clears all event-specific state before the table assigns a new event.
    package override func prepareForReuse() {
        super.prepareForReuse()
        pressTarget.press = { false }
        targetFocused = false
        timestamp.stringValue = ""
        timestamp.isHidden = true
        sender.stringValue = ""
        marks = []
        excerpt.stringValue = ""
        background.reset()
        portrait.show(.unknown)
    }

    /// Lays out the same frames used by the gallery and the AppKit table.
    package override func layout() {
        super.layout()
        let reading = ActivityCardGeometry.readingWidth(bounds.width)
        if wide != reading {
            wide = reading
            style = resolve(effectiveAppearance, wide)
            applyStyle()
        }
        let width = timestamp.isHidden ? 0 : ceil(timestamp.attributedStringValue.size().width) + 4
        let frames = ActivityCardGeometry.mention(in: bounds, timeWidth: width, nameWidth: ceil(sender.attributedStringValue.size().width) + 4)
        background.frame = frames.card
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func aligned(_ frame: CGRect) -> CGRect {
            rtl ? Self.mirror(frame, in: bounds.minX + bounds.maxX) : frame
        }
        timestamp.frame = aligned(frames.context)
        sender.frame = aligned(frames.sender)
        excerpt.frame = aligned(frames.preview)
        portrait.frame = aligned(frames.portrait)
    }

    /// Reflects the measured leading column without changing its width.
    private static func mirror(_ frame: CGRect, in width: CGFloat) -> CGRect {
        CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    /// The three text roles track the same appearance as their surface.
    private func applyStyle() {
        timestamp.font = style.contextFont
        timestamp.textColor = style.contextInk
        sender.font = style.senderFont
        sender.textColor = style.senderInk
        setExcerpt(excerpt.stringValue)
        background.palette = style.palette
        portrait.unknownFill = style.unknownFill
    }

    private func setExcerpt(_ text: String) {
        let line = NSMutableAttributedString(string: text, attributes: [.font: style.excerptFont, .foregroundColor: style.excerptInk])
        if let colours = style.ownMention {
            for mark in marks where mark.lowerBound >= 0 && mark.upperBound <= line.length {
                line.addAttributes([.foregroundColor: colours.ink, .backgroundColor: colours.fill], range: NSRange(mark))
            }
        }
        excerpt.attributedStringValue = line
    }
}
