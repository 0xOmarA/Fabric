import AppKit
import FabricComponents
import Testing

/// Renders the C35 component controls in both their resting and reached states.
@MainActor
struct ConversationHeaderGalleryTests {
    /// Outlined actions, bare glyphs, the privacy badge and the tab underline share the shell's layout.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func headerControlsInTheConversationCard(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let pane = NSViewController()
        pane.view = NSView()
        let card = ConversationCardSlotsController(pane: pane, headerHeight: 87)
        let header = NSViewController()
        let headerView = ConversationCardContent(frame: CGRect(x: 0, y: 0, width: 560, height: 87))
        header.view = headerView
        card.slots.fill(.header, with: header)
        card.showsHeader = true
        let restBox = HeaderButtonOutline {
            _ in HeaderOutlineColours(edge: .separatorColor, hover: .selectedContentBackgroundColor)
        }
        let callImage = NSImageView()
        callImage.image = NSImage(systemSymbolName: "headphones", accessibilityDescription: nil)
        callImage.imageScaling = .scaleNone
        restBox.contentView = callImage
        let box = HeaderButtonOutline {
            _ in HeaderOutlineColours(edge: .separatorColor, hover: .selectedContentBackgroundColor)
        }
        let label = ConversationHeaderChrome.label("12")
        label.alignment = .center
        label.font = NSFont.systemFont(ofSize: 13)
        label.sizeToFit()
        label.frame.origin = CGPoint(x: (38 - label.frame.width) / 2, y: (28 - label.frame.height) / 2)
        let countArea = NSView()
        countArea.addSubview(label)
        box.contentView = countArea
        box.showHover(true)
        let glyph = IconButtonView(
            image: NSImage(systemSymbolName: "bell", accessibilityDescription: "Notifications"), label: "Notifications", shape: .header,
            colours: IconButtonColours(ink: .labelColor, hover: .quaternaryLabelColor))
        glyph.setHovered(true, animated: false)
        let title = ConversationHeaderChrome.label("Design review")
        title.font = NSFont.systemFont(ofSize: 18, weight: .black)
        let titleButton = HeaderFocusControl(transparentTitle: true)
        let badge = HeaderPrivacyBadge(
            title: "Not encrypted", hint: "Messages use the room's current encryption setting",
            font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            image: NSImage(systemSymbolName: "shield.slash", accessibilityDescription: nil)
        ) { _ in
            HeaderBadgeMaterial(fill: .quaternaryLabelColor, ink: .labelColor, edge: appearance.increasedContrast ? .labelColor : nil, line: 1)
        }
        let line = ConversationHeaderChrome()
        line.show(.separatorColor)
        let underline = HeaderUnderline(radius: 1)
        underline.show(.controlAccentColor)
        let parts: [(NSView, CGRect)] = [
            (title, CGRect(x: 15, y: 11, width: 150, height: 28)),
            (titleButton, CGRect(x: 11, y: 11, width: 154, height: 28)),
            (badge, CGRect(x: 158, y: 15, width: badge.fittingWidth, height: 20)),
            (restBox, CGRect(x: 402, y: 11, width: 58, height: 28)),
            (box, CGRect(x: 469, y: 11, width: 38, height: 28)),
            (glyph, CGRect(x: 518, y: 11, width: 28, height: 28)),
            (ConversationHeaderChrome.label("Messages"), CGRect(x: 25, y: 61, width: 70, height: 20)),
            (line, CGRect(x: 0, y: 86, width: 560, height: 1)),
            (underline, CGRect(x: 18, y: 85, width: 72, height: 2)),
        ]
        for (part, frame) in parts {
            part.frame = frame
            headerView.addSubview(part)
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: headerView.frame.size, appearance: appearance) { _ in
            headerView.wantsLayer = true
            NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
                headerView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            return headerView
        })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SEARCH_PARTS_GALLERY"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("conversation-header-\(appearance).png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }

        // Assert
        #expect(card.slots.controller(in: .header) === header)
        #expect(!restBox.isHovered && box.isHovered && glyph.isHovered)
        #expect(titleButton.focusRingMaskBounds == titleButton.bounds)
        #expect(underline.hitTest(.zero) == nil)
    }
}
