import AppKit
import FabricComponents
import Testing

/// The message action strip and sender hit target.
@MainActor
struct MessageActionStripGalleryTests {
    /// The strip shows its whole set in one size, More drawn pressed while its menu shows; there is no smaller strip
    /// (the owner's report of 2026-11-24: one bar for every message).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theStripShowsItsWholeSet(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let bar = TimelineHoverBar(
            title: "Message actions", cellColours: IconButtonColours(ink: .labelColor, hover: .selectedContentBackgroundColor, pressed: .separatorColor),
            edgeInk: .separatorColor, surface: .textBackgroundColor,
            emojiFont: .systemFont(ofSize: 16)
        ) { cell in
            switch cell {
            case .emoji: .init("React")
            case .addReaction: .init("Add Reaction", image: NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil))
            case .replyInThread: .init("Reply in Thread", image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil))
            case .forward: .init("Forward", image: NSImage(systemSymbolName: "arrowshape.turn.up.right", accessibilityDescription: nil))
            case .reply: .init("Reply", image: NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil))
            case .openInConversation: .init("Open in conversation", image: NSImage(systemSymbolName: "number", accessibilityDescription: nil))
            case .viewThread: .init("View thread", image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil))
            case .replyToThread: .init("Reply to thread", image: NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil))
            case .more: .init("More Actions", image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil))
            }
        }
        let actions: [TimelineHoverBar.Cell] = [.emoji("👍"), .emoji("✨"), .emoji("🙌"), .addReaction, .replyInThread, .forward, .reply, .more]

        // Act
        bar.show(actions, disabled: [.forward], selected: ["👍"])
        bar.pressMore(true)
        let full = try #require(ComponentGallery.bitmap(size: CGSize(width: bar.width, height: 40), appearance: appearance) { _ in bar })

        // Assert
        #expect(bar.cells == actions)
        #expect(bar.width == TimelineHoverBar.width(of: actions))
        #expect(bar.isMorePressed)
        try Self.write(full, name: "message-actions", appearance: appearance)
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
