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
        /// A warning that can be dismissed and has a server quote.
        case quotedWarning
        /// A notice with two remedies, with the primary last.
        case alternatives

        /// The title the client reads first.
        var title: String {
            switch self {
            case .informational: "Server maintenance"
            case .warning: "This Mac is signed out"
            case .quotedWarning: "Changes could not be saved"
            case .alternatives: "Recover your messages"
            }
        }

        /// Details follow the title before any action.
        var body: String {
            switch self {
            case .informational: "example.org will be back in a few minutes."
            case .warning: "Sign in again to keep taking part in conversations."
            case .quotedWarning: ""
            case .alternatives: "Try your recovery key first if you still have it."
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
            case .warning: ["Sign In Again"]
            case .quotedWarning: ["Details"]
            case .alternatives: ["Import Keys", "Use Recovery Key"]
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
            _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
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
                let bottom = max(pass.quote?.maxY ?? 0, pass.body.maxY, pass.title.maxY)
                #expect(pass.actions.allSatisfy { pass.bounds.contains($0) })
                #expect(action.maxX == pass.bounds.maxX - (pass.close == nil ? 12 : 36))
                if pass.under {
                    #expect(action.minY == bottom + 10 && action.maxY + 12 == pass.bounds.maxY)
                } else {
                    #expect(action.minX >= pass.title.maxX + 12)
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

    /// Uses display facts, native test controls and an edge without depending on the app or Settings.
    private static func card(
        _ variant: Variant, appearance: ComponentGalleryAppearance,
        action: @escaping (String) -> Void = { _ in }, announce: ((String, NSView) -> Void)? = nil
    ) throws -> (card: NoticeCardView, edge: CALayer) {
        let title = NSFont.systemFont(ofSize: 13, weight: .bold)
        let body = NSFont.systemFont(ofSize: 13)
        let edge = CALayer()
        let symbol = try #require(NSImage(systemSymbolName: variant == .informational ? "info.circle.fill" : "exclamationmark.triangle.fill",
                                          accessibilityDescription: nil))
        symbol.size = CGSize(width: 20, height: 20)
        let text = appearance == .dark || appearance == .increasedDark ? NSColor.white : .black
        let look = NoticeCardLook(fill: fill(variant, appearance: appearance), symbol: .systemOrange, text: text, quote: text, edge: appearance.increasedContrast ? text : nil)
        let actions = variant.actions.map { title in
            (Self.button(title), { action(title) })
        }
        let close: (NSButton, () -> Void)? = variant == .quotedWarning ? (button("Close"), { action("Close") }) : nil
        let card = NoticeCardView(
            title: NSAttributedString(string: variant.title, attributes: [.font: title]),
            body: NSAttributedString(string: variant.body, attributes: [.font: body]),
            quote: variant.quote.map { NSAttributedString(string: $0, attributes: [.font: body]) },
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

    /// Distinct fixture colours expose a lost warning or information fill in both appearances.
    private static func fill(_ variant: Variant, appearance: ComponentGalleryAppearance) -> NSColor {
        let dark = appearance == .dark || appearance == .increasedDark
        if variant == .informational {
            return dark ? .blue : .cyan
        }
        return dark ? .brown : .yellow
    }

    /// A test action has the same 28-point height as the product's outlined button.
    private static func button(_ title: String) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.sizeToFit()
        button.frame.size.height = 28
        return button
    }
}
