import AppKit
import FabricComponents
import Testing

/// The message action strip and sender hit target.
@MainActor
struct MessageActionStripGalleryTests {
    /// The full and compact strips keep a clear gap from neighboring message text.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func narrowPlacementOffersTheMenuInClearSpace(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let viewport = CGRect(x: 0, y: 0, width: 320, height: 210)
        let preferred = CGRect(x: 29, y: 34, width: 273, height: 40)
        let above = CGRect(x: 64, y: 28, width: 232, height: 18)
        let sender = CGRect(x: 64, y: 60, width: 158, height: 18)
        let body = CGRect(x: 64, y: 82, width: 158, height: 18)
        let bar = TimelineHoverBar(
            title: "Message actions", ink: .labelColor, hoverInk: .selectedContentBackgroundColor, edgeInk: .separatorColor,
            emojiFont: .systemFont(ofSize: 16)
        ) { cell in
            switch cell {
            case .emoji: .init("React")
            case .addReaction: .init("Add Reaction", image: NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil))
            case .replyInThread: .init("Reply in Thread", image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil))
            case .forward: .init("Forward", image: NSImage(systemSymbolName: "arrowshape.turn.up.right", accessibilityDescription: nil))
            case .reply: .init("Reply", image: NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil))
            case .more: .init("More Actions", image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil))
            }
        }
        let actions: [TimelineHoverBar.Cell] = [.emoji("👍"), .emoji("✨"), .emoji("🙌"), .addReaction, .replyInThread, .forward, .reply, .more]

        // Act
        bar.show(actions, disabled: [.forward], selected: ["👍"])
        let full = try #require(ComponentGallery.bitmap(size: CGSize(width: bar.width, height: 40), appearance: appearance) { _ in bar })
        let placement = try #require(MessageHoverClearance.place(
            preferred: preferred, compactWidth: TimelineHoverBar.width(of: [.more]), viewport: viewport,
            ink: [above, sender, body], textGap: 8, rightToLeft: false))
        bar.show([.more], disabled: [])
        bar.pressMore(true)
        let compact = try #require(ComponentGallery.bitmap(size: placement.frame.size, appearance: appearance) { _ in bar })

        // Assert
        #expect(bar.cells == [.more])
        #expect(placement.compact && placement.frame.height == 40)
        #expect(![above, sender, body].contains { $0.insetBy(dx: -8, dy: -8).intersects(placement.frame) })
        #expect(bar.isMorePressed)
        try Self.write(full, name: "message-actions", appearance: appearance)
        try Self.write(compact, name: "message-actions-compact", appearance: appearance)
    }

    /// Reaching a sender's name paints its underline. The avatar stays clear.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func underlineOnlyPaintsOverTheName(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let target = SenderHitTargetView(frame: .zero)
        let size = CGSize(width: 140, height: 21)
        target.part = .name(font: .systemFont(ofSize: 15), colour: .labelColor)

        // Act
        target.showUnderline(true)
        let named = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in target })
        target.part = .picture
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in target })

        // Assert
        #expect((0..<named.pixelsHigh).contains { (named.colorAt(x: 80, y: $0)?.alphaComponent ?? 0) > 0 })
        #expect((0..<picture.pixelsHigh).allSatisfy { picture.colorAt(x: 80, y: $0)?.alphaComponent == 0 })
        try Self.write(named, name: "sender-underline", appearance: appearance)
    }

    /// Saves the offscreen case for visual inspection.
    static func write(_ image: NSBitmapImageRep, name: String, appearance: ComponentGalleryAppearance) throws {
        guard let path = ProcessInfo.processInfo.environment["FABRIC_MESSAGE_GALLERY"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(image.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent("\(name)-\(appearance).png"))
    }
}
