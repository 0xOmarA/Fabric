import AppKit
import FabricComponents
import Testing

/// The ordinary header and custom slots use the same mounted right-card frame.
@MainActor
struct SideCardFrameGalleryTests {
    /// The frame is tested at the minimum useful width with and without its temporary slots.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func slotsKeepTheBodyAndNativeCloseInPlace(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        var closes = 0
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close") ?? NSImage(), target: nil, action: nil)
        close.isBordered = false
        let header = SideCardFrame.Header(
            close: close, font: .systemFont(ofSize: 18, weight: .black),
            measure: .init(titleRow: 51, leading: 20, trailing: 8, closeSide: 34, gap: 8),
            ink: { (.labelColor, .secondaryLabelColor) })
        header.show(title: "Conversation details")
        header.onClose = { closes += 1 }
        let body = FlippedContainerView()
        let bodyText = NSTextField(labelWithString: "The same conversation")
        bodyText.lineBreakMode = .byTruncatingTail
        bodyText.frame = CGRect(x: 20, y: 14, width: 200, height: 24)
        body.addSubview(bodyText)
        let customHeader = NSTextField(labelWithString: "Thread")
        customHeader.font = .systemFont(ofSize: 18, weight: .bold)
        let composer = NSButton(title: "Reply", target: nil, action: nil)
        let size = CGSize(width: 240, height: 160)
        let card = SideCardFrame(content: body, defaultHeader: header, defaultHeaderHeight: 51)
        card.wantsLayer = true
        NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }

        // Act
        let plain = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(plain, named: "right-card-default-\(appearance)")
        let plainBody = body.frame
        let headerPart = try #require(header.subviews.first)
        let title = headerPart.frame
        close.performClick(nil)
        card.headerHeight = 45
        card.showHeader(customHeader)
        card.showFooter(composer)
        let thread = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(thread, named: "right-card-thread-\(appearance)")
        let mounted = (customHeader.frame, body.frame, composer.frame, header.isHidden)
        card.showHeader(nil)
        card.showFooter(nil)
        card.layoutSubtreeIfNeeded()

        // Assert
        #expect(closes == 1 && header.accessibilityLabel() == "Conversation details")
        #expect(title.maxX + 8 <= close.frame.minX && close.frame.maxX == size.width - 8)
        #expect(body.isFlipped && card.subviews.contains { $0 === body })
        #expect(plainBody == CGRect(x: 0, y: 51, width: size.width, height: size.height - 51))
        #expect(mounted.3 && mounted.0.height == 45 && mounted.1.minY == mounted.0.maxY)
        #expect(mounted.2.height > 0 && mounted.1.maxY == mounted.2.minY && mounted.2.maxY == size.height)
        #expect(!header.isHidden && body.frame == plainBody && card.subviews == [body, header])
        #expect(SideCardFrame.cardBounds(in: card.bounds, leading: 2, trailing: 4, rightToLeft: true).origin.x == 4)
    }
}
