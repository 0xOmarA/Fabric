import AppKit
import FabricComponents
import Testing

/// C37 follows the same narrow and wide fit for account and Settings notices.
@MainActor
struct NoticeCardGalleryTests {
    /// The visible differences a host can offer for a card.
    enum Variant: CaseIterable, Sendable {
        /// A silent notice with no action or close.
        case informational
        /// A warning with one remedy.
        case warning
        /// One line of text beside a taller action.
        case shortAction
        /// A warning that can be dismissed and has a server quote.
        case quotedWarning
        /// A notice with two remedies, with the primary last.
        case alternatives
        /// A server notice with a validated administrator link.
        case administratorLink

        /// The title the client reads first.
        var title: String {
            switch self {
            case .informational: "Server maintenance"
            case .warning, .shortAction: "This Mac is signed out"
            case .quotedWarning: "Changes could not be saved"
            case .alternatives: "Recover your messages"
            case .administratorLink: "Message from example.org"
            }
        }

        /// Details follow the title before any action.
        var body: String {
            switch self {
            case .informational: "example.org will be back in a few minutes."
            case .warning: "Sign in again to keep taking part in conversations."
            case .quotedWarning, .shortAction: ""
            case .alternatives: "Try your recovery key first if you still have it."
            case .administratorLink: "The server has reached its usage limit."
            }
        }

        /// Only a card with an actual quote shows a quote.
        var quote: String? {
            self == .quotedWarning ? "example.org says: Your settings are locked." : nil
        }

        /// Ordered remedies. The primary is always last.
        var actions: [String] {
            switch self {
            case .informational: []
            case .warning, .shortAction: ["Sign In Again"]
            case .quotedWarning: ["Details"]
            case .alternatives: ["Import Keys", "Use Recovery Key"]
            case .administratorLink: ["Contact Administrator…", "Show Notice"]
            }
        }
    }

    /// A card's narrow actions must stay below the copy and wide actions remain trailing.
    @Test(arguments: Variant.allCases, ComponentGalleryAppearance.allCases)
    func remedyRowKeepsItsOrderAndStaysInsideTheCard(_ variant: Variant, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let fixture = try Self.card(variant, appearance: appearance)
        let card = fixture.card
        let widths: [CGFloat] = [360, 559, 560, 720]

        // Act
        let passes = try widths.map { width in
            let size = CGSize(width: width, height: card.fittedHeight(forWidth: width))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
            try FrameGalleryPicture.write(bitmap, named: "notice-card-\(variant)-\(Int(width))-\(appearance)")
            return (bounds: card.bounds, title: card.headingLabel.frame, body: card.bodyLabel.frame,
                    quote: card.quoteLabel?.frame, actions: card.actionControls.map(\.frame),
                    close: card.closeControl?.frame, under: card.buttonsUnderText)
        }

        // Assert
        #expect(card.accessibilityRole() == .group && card.accessibilityLabel() == variant.title)
        #expect(card.quoteLabel?.stringValue == variant.quote)
        #expect(card.actionControls.map(\.title) == variant.actions)
        #expect(card.actionControls.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect((card.closeControl != nil) == (variant == .quotedWarning))
        #expect(card.layer?.backgroundColor == Self.fill(variant, appearance: appearance).cgColor)
        #expect(card.layer?.cornerRadius == 12 && card.glyph.image?.size == CGSize(width: 20, height: 20))
        #expect(fixture.edge.isHidden == !appearance.increasedContrast)
        for pass in passes {
            #expect(pass.title.minX == 46 && pass.title.minY == 12)
            #expect(pass.bounds.contains(pass.title) && (pass.body.isEmpty || pass.bounds.contains(pass.body)))
            #expect(pass.under == (pass.bounds.width < 560))
            if let action = pass.actions.last {
                let bottom = max(pass.quote?.maxY ?? 0, pass.body.isEmpty ? 0 : pass.body.maxY, pass.title.maxY)
                #expect(pass.actions.allSatisfy { pass.bounds.contains($0) })
                #expect(action.maxX == pass.bounds.maxX - (pass.close == nil ? 12 : 36))
                if pass.under {
                    #expect(action.minY == bottom + 10 && action.maxY + 12 == pass.bounds.maxY)
                } else {
                    #expect(action.minX >= pass.title.maxX + 12)
                    #expect(max(bottom, action.maxY) + 12 == pass.bounds.maxY)
                    if variant == .shortAction {
                        #expect(action.maxY > bottom)
                    }
                }
                if let first = pass.actions.first, pass.actions.count == 2 {
                    #expect(first.maxX + 8 == action.minX && first.minY == action.minY)
                }
            }
            if let close = pass.close {
                #expect(pass.bounds.contains(close) && close.size == CGSize(width: 20, height: 20))
                #expect(pass.bounds.maxX - close.maxX == 8)
                #expect(pass.body.height == 0)
            }
        }
    }

    /// The contact remains selectable and fully visible even when a quote uses its two-line budget.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func administratorTextHasItsOwnSelectableLine(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let contact = "Administrator: " + Array(repeating: "@administrator-at-the-regional-help-desk:example.org", count: 8).joined(separator: " ")
        let count = "and 1 more notice"
        let card = try Self.card(.quotedWarning, appearance: appearance, administrator: contact, additionalNotices: count).card
        let withLink = try Self.card(.administratorLink, appearance: appearance).card
        let administrator = try #require(card.administratorLabel)
        let quote = try #require(card.quoteLabel)
        let more = try #require(card.additionalNoticesLabel)
        let action = try #require(card.actionControls.first)

        // Act
        let sizes = try [CGFloat(359), NoticeCardView.narrowWidth].map { width in
            let size = CGSize(width: width, height: card.fittedHeight(forWidth: width))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
            try FrameGalleryPicture.write(bitmap, named: "notice-administrator-\(Int(width))-\(appearance)")
            return (width: width, card: card.bounds, administrator: administrator.frame, quote: quote.frame, more: more.frame, action: action.frame)
        }
        let linkSize = CGSize(width: 559, height: withLink.fittedHeight(forWidth: 559))
        let link = try #require(ComponentGallery.bitmap(size: linkSize, appearance: appearance) { _ in withLink })
        try FrameGalleryPicture.write(link, named: "notice-contact-link-\(appearance)")

        // Assert
        #expect(administrator.stringValue == contact && administrator.isSelectable && !administrator.isEditable)
        #expect(administrator.maximumNumberOfLines == 0 && administrator.lineBreakMode == .byWordWrapping)
        #expect(quote.maximumNumberOfLines == 2 && !quote.isSelectable)
        #expect(more.stringValue == count && !more.isSelectable)
        #expect(card.actionControls.map(\.title) == ["Details"])
        #expect(withLink.administratorLabel == nil)
        #expect(withLink.actionControls.map(\.title) == ["Contact Administrator…", "Show Notice"])
        #expect(withLink.actionControls.allSatisfy { $0.keyEquivalent.isEmpty })
        for size in sizes {
            #expect(size.administrator.minX == size.quote.minX && size.administrator.minY == size.quote.maxY + 2)
            #expect(size.administrator.height > 2 * size.quote.height)
            #expect(size.more.minY == size.administrator.maxY + 2)
            #expect(size.card.contains(size.administrator) && size.card.contains(size.more))
            if size.width < NoticeCardView.narrowWidth {
                #expect(size.action.minY == size.more.maxY + 10)
            }
        }
    }

    /// Card actions invoke distinct handlers and an account announcement is posted once, even after reattachment.
    @Test func eachOfferedActionWorksAndRemountDoesNotAnnounceAgain() throws {
        // Arrange
        var actions: [String] = []
        var spoken: [String] = []
        let fixture = try Self.card(.quotedWarning, appearance: .light, action: { actions.append($0) }, announce: { text, _ in spoken.append(text) })
        let card = fixture.card
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 160), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        // Act
        window.contentView = card
        card.actionControls.first?.performClick(nil)
        card.closeControl?.performClick(nil)
        window.contentView = nil
        window.contentView = card

        // Assert
        #expect(actions == ["Details", "Close"])
        #expect(spoken == [Variant.quotedWarning.title])
    }

    /// A hosted health notice occupies exactly its padded size, then returns all of that space when it clears.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func statusSlotCollapsesWhenItsNoticeGoesAway(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let fixture = try Self.card(.shortAction, appearance: appearance)
        let card = fixture.card
        let slot = NoticeCardSlot()
        let controller = NoticeCardSlotController(host: slot)
        let parent = NSViewController()
        parent.view = NSView()
        parent.addChild(controller)
        _ = controller.view
        parent.view.needsLayout = false
        let empty = slot.height(forWidth: 700)

        // Act
        slot.setNotice(card)
        let changed = parent.view.needsLayout
        let size = CGSize(width: 700, height: slot.height(forWidth: 700))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            slot.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                slot.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return slot
        })
        try FrameGalleryPicture.write(bitmap, named: "notice-slot-\(appearance)")
        let placed = card.frame
        slot.setNotice(nil)

        // Assert
        #expect(empty == 0 && slot.height(forWidth: 700) == 0)
        #expect(changed)
        #expect(placed.origin == CGPoint(x: 8, y: 8))
        #expect(placed.width == 684 && placed.maxY == size.height - 8)
        #expect(slot.subviews.isEmpty)
    }

    /// Uses display facts, native test controls and an edge without depending on the app or Settings.
    private static func card(
        _ variant: Variant, appearance: ComponentGalleryAppearance, administrator: String? = nil, additionalNotices: String? = nil,
        action: @escaping (String) -> Void = { _ in }, announce: ((String, NSView) -> Void)? = nil
    ) throws -> (card: NoticeCardView, edge: CALayer) {
        let title = NSFont.systemFont(ofSize: 13, weight: .bold)
        let body = NSFont.systemFont(ofSize: 13)
        let edge = CALayer()
        let symbol = try #require(NSImage(systemSymbolName: variant == .informational ? "info.circle.fill" : "exclamationmark.triangle.fill",
                                          accessibilityDescription: nil))
        symbol.size = CGSize(width: 20, height: 20)
        let text = appearance == .dark || appearance == .increasedDark ? NSColor.white : .black
        let look = NoticeCardLook(
            fill: fill(variant, appearance: appearance), symbol: symbolInk(variant, appearance: appearance),
            text: text, quote: text, edge: appearance.increasedContrast ? text : nil)
        let actions = variant.actions.map { title in
            (Self.button(title), { action(title) })
        }
        let close: (NSButton, () -> Void)? = variant == .quotedWarning ? (closeButton(), { action("Close") }) : nil
        let card = NoticeCardView(
            title: NSAttributedString(string: variant.title, attributes: [.font: title]),
            body: NSAttributedString(string: variant.body, attributes: [.font: body]),
            quote: variant.quote.map { NSAttributedString(string: $0, attributes: [.font: body]) },
            administrator: administrator.map { NSAttributedString(string: $0, attributes: [.font: body]) },
            additionalNotices: additionalNotices.map { NSAttributedString(string: $0, attributes: [.font: body]) },
            image: symbol, glyphInk: nil, titleCapHeight: title.capHeight, actions: actions, close: close,
            look: { _ in look }, edgeLayer: edge, placeEdge: { bounds, radius, ink in
                edge.frame = bounds
                edge.cornerRadius = radius
                edge.borderColor = ink?.cgColor
                edge.borderWidth = 1
                edge.isHidden = ink == nil
            }, announce: announce)
        return (card, edge)
    }

    /// The C37 information and warning fills, with dark alpha composited over the card.
    private static func fill(_ variant: Variant, appearance: ComponentGalleryAppearance) -> NSColor {
        let (info, warning): (UInt32, UInt32) = switch appearance {
        case .light: (0xE8F2FC, 0xFDF3D6)
        case .dark: (0x1A2F3A, 0x383224)
        case .increasedLight: (0xDCEBFA, 0xFBEBC0)
        case .increasedDark: (0x193440, 0x423922)
        }
        return colour(variant == .informational ? info : warning)
    }

    /// The C37 glyphs retain their distinct information and warning ink.
    private static func symbolInk(_ variant: Variant, appearance: ComponentGalleryAppearance) -> NSColor {
        let (info, warning): (UInt32, UInt32) = switch appearance {
        case .light: (0x0F5C99, 0x8A6200)
        case .dark: (0x4CB4DE, 0xF2C15A)
        case .increasedLight: (0x0A4778, 0x6B4C00)
        case .increasedDark: (0x9AD6F2, 0xFFD27A)
        }
        return colour(variant == .informational ? info : warning)
    }

    /// The gallery injects the design palette in sRGB.
    private static func colour(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// The dismiss target uses the same symbol-only arrangement as the app.
    private static func closeButton() -> NSButton {
        let close = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close") ?? NSImage(),
            target: nil, action: nil)
        close.isBordered = false
        return close
    }

    /// A test action has the same 28-point height as the product's outlined button.
    private static func button(_ title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.sizeToFit()
        button.frame.size.height = 28
        return button
    }
}
