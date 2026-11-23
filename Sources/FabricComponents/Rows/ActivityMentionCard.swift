package import AppKit
package import FabricCore

/// A neutral activity entry with its own portrait, text, interaction state and event identity.
package final class ActivityMentionCard: NSView {
    /// The two distinct parts of a mention's context line.
    package struct ContextParts {
        /// The room name when the list supplies a separately measured timestamp.
        let room: String
        /// The timestamp including its visible separator.
        let time: String
        /// The join-rule or direct-conversation symbol shown before the room.
        let glyph: NSImage?

        /// Both parts draw within the current context line.
        package init(room: String, time: String, glyph: NSImage? = nil) {
            self.room = room
            self.time = time
            self.glyph = glyph
        }
    }

    /// Display facts supplied by the account's visible Mentions collection.
    package struct Content {
        /// The event to open.
        package let event: EventId
        /// The known address for an asynchronously delivered portrait.
        package let address: MxcUri?
        /// The conversation and time above the sender.
        package let context: String
        /// The display's separately fitted room and time, when supplied.
        let contextParts: ContextParts?
        /// The event's sender.
        package let sender: String
        /// The bounded summary.
        package let excerpt: String
        /// UTF-16 ranges of names that the document marks as mentioning this reader.
        let ownMentions: [Range<Int>]
        /// A prepared picture from this account.
        package let picture: PersonPictureState

        /// The content and current picture of the mention.
        package init(
            event: EventId, address: MxcUri?, context: String, sender: String, excerpt: String, picture: PersonPictureState,
            contextParts: ContextParts? = nil, ownMentions: [Range<Int>] = []
        ) {
            self.event = event
            self.address = address
            self.context = context
            self.contextParts = contextParts
            self.sender = sender
            self.excerpt = excerpt
            self.ownMentions = ownMentions
            self.picture = picture
        }
    }

    /// Typography and text inks resolved by the caller from the same appearance as the card.
    package struct Style {
        /// The metadata line's font.
        let contextFont: NSFont
        /// The sender's font.
        let senderFont: NSFont
        /// The excerpt's font.
        let excerptFont: NSFont
        /// The metadata ink.
        let contextInk: NSColor
        /// The sender ink.
        let senderInk: NSColor
        /// The excerpt ink.
        let excerptInk: NSColor
        /// Ink for the part of the excerpt naming its reader.
        let mentionInk: NSColor?
        /// Fill for the part of the excerpt naming its reader.
        let mentionFill: NSColor?
        /// Fill, edge and state colours.
        let palette: ActivityCard.Palette

        /// The caller supplies the existing design roles.
        package init(contextFont: NSFont, senderFont: NSFont, excerptFont: NSFont,
                     contextInk: NSColor, senderInk: NSColor, excerptInk: NSColor, palette: ActivityCard.Palette,
                     mentionInk: NSColor? = nil, mentionFill: NSColor? = nil) {
            self.contextFont = contextFont
            self.senderFont = senderFont
            self.excerptFont = excerptFont
            self.contextInk = contextInk
            self.senderInk = senderInk
            self.excerptInk = excerptInk
            self.palette = palette
            self.mentionInk = mentionInk
            self.mentionFill = mentionFill
        }
    }

    /// The single rounded card surface shared with the virtualized Threads host.
    private let background: ActivityCardSurface
    /// The conversation and time.
    private let context = NSTextField(labelWithString: "")
    /// Small context artwork, decorative beside the room name.
    private let contextGlyph = NSImageView()
    /// The timestamp keeps its own measured width when the room name is long.
    private let timestamp = NSTextField(labelWithString: "")
    /// The sender's display name.
    private let sender = NSTextField(labelWithString: "")
    /// The event excerpt.
    private let excerpt = NSTextField(wrappingLabelWithString: "")
    /// The foundation picture or its existing outer avatar adapter.
    package let portrait: NSView
    /// Binds the prepared picture to the foundation renderer.
    private let displayPortrait: (PersonPictureState) -> Void
    /// The event whose batch delivery and action are in scope.
    private var content: Content?
    /// The currently bound image identity and pixels.
    package private(set) var picture: PersonPictureState = .unknown
    /// Opens a still-available event. An absent action cannot activate.
    private var open: (() -> Bool)?
    /// The foreground and background roles change together when the window appearance changes.
    package var style: Style {
        didSet { applyStyle() }
    }

    /// An empty card. The app's native table registers it in the existing key loop.
    package init(style: Style, portrait: NSView, displayPortrait: @escaping (PersonPictureState) -> Void) {
        self.style = style
        self.portrait = portrait
        self.displayPortrait = displayPortrait
        background = ActivityCardSurface(palette: style.palette)
        super.init(frame: .zero)
        excerpt.maximumNumberOfLines = ActivityCardGeometry.mentionPreviewLines
        excerpt.lineBreakMode = .byWordWrapping
        excerpt.cell?.truncatesLastVisibleLine = true
        addSubview(background)
        for label in [context, timestamp, sender, excerpt] {
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        context.lineBreakMode = .byTruncatingTail
        contextGlyph.setAccessibilityElement(false)
        contextGlyph.isHidden = true
        addSubview(contextGlyph)
        timestamp.lineBreakMode = .byTruncatingTail
        timestamp.isHidden = true
        sender.lineBreakMode = .byTruncatingTail
        addSubview(portrait)
        setAccessibilityElement(false)
        applyStyle()
    }

    /// The table creates the view with its style.
    package required init?(coder: NSCoder) { nil }

    /// Text columns use top-down coordinates.
    package override var isFlipped: Bool { true }

    /// The native row retains pointer hit testing and forwards its activation here.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows the new event with the same measured geometry. The new action replaces any previous action.
    package func show(_ content: Content, open: @escaping () -> Bool) {
        self.content = content
        self.open = open
        context.stringValue = content.contextParts?.room ?? content.context
        contextGlyph.image = content.contextParts?.glyph
        contextGlyph.isHidden = contextGlyph.image == nil
        timestamp.stringValue = content.contextParts?.time ?? ""
        timestamp.isHidden = timestamp.stringValue.isEmpty
        sender.stringValue = content.sender
        updateExcerpt()
        showPicture(content.picture)
        needsLayout = true
    }

    /// Opens the same event through the table's click, Return, or accessibility action.
    package func activate() -> Bool {
        open?() ?? false
    }

    /// The single label the table's accessibility target exposes.
    package var spokenLabel: String? {
        guard let content else { return nil }
        return [content.sender, content.context, content.excerpt].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Applies the supplied pixels only while the event and address still identify this card.
    package func showPhoto(_ image: CGImage, for event: EventId, address: MxcUri) {
        guard let content, content.event == event, content.address == address, picture.pixels !== image else {
            return
        }
        showPicture(.photo(picture.user, image))
    }

    /// The table forwards its own chosen row and keyboard emphasis without drawing an extra plate.
    package func showSelection(_ selected: Bool, emphasized: Bool) {
        background.showSelection(selected, emphasized: emphasized)
    }

    /// Clears the old event, action and picture request when the table reuses this slot.
    package func reset() {
        content = nil
        open = nil
        context.stringValue = ""
        contextGlyph.image = nil
        contextGlyph.isHidden = true
        timestamp.stringValue = ""
        timestamp.isHidden = true
        sender.stringValue = ""
        excerpt.stringValue = ""
        background.reset()
        showPicture(.unknown)
    }

    /// Lays out the same frames used by the gallery and the AppKit table.
    package override func layout() {
        super.layout()
        let frames = ActivityCardGeometry.mention(in: bounds)
        background.frame = frames.card
        let glyphWidth: CGFloat = contextGlyph.isHidden ? 0 : 12
        let gutter: CGFloat = contextGlyph.isHidden ? 0 : 6
        let roomStart = frames.context.minX + glyphWidth + gutter
        let textWidth = max(frames.context.maxX - roomStart, 0)
        let width = timestamp.isHidden ? 0 : min(ceil(timestamp.attributedStringValue.size().width) + 4, textWidth)
        let glyph = CGRect(x: frames.context.minX, y: frames.context.midY - glyphWidth / 2, width: glyphWidth, height: glyphWidth)
        // The time follows the room name on the line ("Review board · 9:35 PM"); only a long name gives up width to it.
        let natural = context.stringValue.isEmpty ? 0 : ceil(context.attributedStringValue.size().width) + 4
        let roomWidth = timestamp.isHidden ? textWidth - width : min(natural, textWidth - width)
        let room = CGRect(x: roomStart, y: frames.context.minY, width: roomWidth, height: frames.context.height)
        let time = CGRect(x: room.maxX, y: frames.context.minY, width: width, height: frames.context.height)
        if userInterfaceLayoutDirection == .rightToLeft {
            let width = bounds.minX + bounds.maxX
            context.frame = Self.mirror(room, in: width)
            timestamp.frame = Self.mirror(time, in: width)
            contextGlyph.frame = Self.mirror(glyph, in: width)
            sender.frame = Self.mirror(frames.sender, in: width)
            excerpt.frame = Self.mirror(frames.preview, in: width)
            portrait.frame = Self.mirror(frames.portrait, in: width)
        } else {
            context.frame = room
            timestamp.frame = time
            contextGlyph.frame = glyph
            sender.frame = frames.sender
            excerpt.frame = frames.preview
            portrait.frame = frames.portrait
        }
    }

    /// Reflects the measured leading column without changing its width.
    private static func mirror(_ frame: CGRect, in width: CGFloat) -> CGRect {
        CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }

    /// The component retains the currently displayed pixels for reuse checks.
    private func showPicture(_ state: PersonPictureState) {
        picture = state
        displayPortrait(state)
    }

    /// The three text roles track the same appearance as their surface.
    private func applyStyle() {
        context.font = style.contextFont
        context.textColor = style.contextInk
        contextGlyph.contentTintColor = style.contextInk
        timestamp.font = style.contextFont
        timestamp.textColor = style.contextInk
        sender.font = style.senderFont
        sender.textColor = style.senderInk
        excerpt.font = style.excerptFont
        excerpt.textColor = style.excerptInk
        background.palette = style.palette
        updateExcerpt()
    }

    /// Paints just the identity-marked part of the excerpt with the shared inline pill.
    private func updateExcerpt() {
        guard let content else { return }
        guard !content.ownMentions.isEmpty, let ink = style.mentionInk, let fill = style.mentionFill else {
            excerpt.stringValue = content.excerpt
            return
        }
        let text = NSMutableAttributedString(string: content.excerpt, attributes: [.font: style.excerptFont, .foregroundColor: style.excerptInk])
        for range in content.ownMentions.reversed() {
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= text.length else { continue }
            let bounds = NSRange(location: range.lowerBound, length: range.count)
            let marked = (text.string as NSString).substring(with: bounds)
            let attachment = InlineMentionPill.attachment(text: marked, font: style.excerptFont, ink: ink, background: fill)
            text.replaceCharacters(in: bounds, with: NSAttributedString(attachment: attachment))
        }
        excerpt.attributedStringValue = text
    }
}
