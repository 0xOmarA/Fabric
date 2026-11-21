package import AppKit
package import FabricCore

/// A neutral activity entry with its own portrait, text, interaction state and event identity.
package final class ActivityMentionCard: NSView {
    /// Display facts supplied by the account's visible Mentions collection.
    package struct Content {
        /// The event to open.
        package let event: EventId
        /// The known address for an asynchronously delivered portrait.
        package let address: MxcUri?
        /// The conversation and time above the sender.
        package let context: String
        /// The event's sender.
        package let sender: String
        /// The bounded summary.
        package let excerpt: String
        /// A prepared picture from this account.
        package let picture: PersonPictureState

        /// The content and current picture of the mention.
        package init(event: EventId, address: MxcUri?, context: String, sender: String, excerpt: String, picture: PersonPictureState) {
            self.event = event
            self.address = address
            self.context = context
            self.sender = sender
            self.excerpt = excerpt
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
        /// Fill, edge and state colours.
        let palette: ActivityCard.Palette

        /// The caller supplies the existing design roles.
        package init(contextFont: NSFont, senderFont: NSFont, excerptFont: NSFont,
                     contextInk: NSColor, senderInk: NSColor, excerptInk: NSColor, palette: ActivityCard.Palette) {
            self.contextFont = contextFont
            self.senderFont = senderFont
            self.excerptFont = excerptFont
            self.contextInk = contextInk
            self.senderInk = senderInk
            self.excerptInk = excerptInk
            self.palette = palette
        }
    }

    /// The single rounded card surface shared with the virtualized Threads host.
    private let background: ActivityCardSurface
    /// The conversation and time.
    private let context = NSTextField(labelWithString: "")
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
        addSubview(background)
        for label in [context, sender, excerpt] {
            label.lineBreakMode = .byTruncatingTail
            label.setAccessibilityElement(false)
            addSubview(label)
        }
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
        context.stringValue = content.context
        sender.stringValue = content.sender
        excerpt.stringValue = content.excerpt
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
        if userInterfaceLayoutDirection == .rightToLeft {
            let width = bounds.minX + bounds.maxX
            context.frame = Self.mirror(frames.context, in: width)
            sender.frame = Self.mirror(frames.sender, in: width)
            excerpt.frame = Self.mirror(frames.preview, in: width)
            portrait.frame = Self.mirror(frames.portrait, in: width)
        } else {
            context.frame = frames.context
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
        sender.font = style.senderFont
        sender.textColor = style.senderInk
        excerpt.font = style.excerptFont
        excerpt.textColor = style.excerptInk
        background.palette = style.palette
    }
}
