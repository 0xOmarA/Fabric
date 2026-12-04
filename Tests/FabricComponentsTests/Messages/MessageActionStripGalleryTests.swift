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

    /// The bar is solid inside its edge (V2N-21: over a narrow window it lies on the words of the message above, which
    /// showed between its cells through the glass and left two rows unreadable): drawn over a red ground, no point inside
    /// its shape is the ground's red.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nothingUnderTheBarShowsThrough(_ appearance: ComponentGalleryAppearance) throws {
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
            case .more: .init("More Actions", image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil))
            }
        }
        bar.show([.addReaction, .replyInThread, .forward, .reply, .more], disabled: [], selected: [])
        let size = CGSize(width: bar.width + 20, height: 60)
        let ground = NSView(frame: NSRect(origin: .zero, size: size))
        ground.wantsLayer = true
        ground.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        bar.frame = NSRect(x: 10, y: 10, width: bar.width, height: 40)
        ground.addSubview(bar)

        // Act
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ground })
        let scale = CGFloat(picture.pixelsWide) / size.width
        let inside = (x: Int((10 + 3) * scale)..<Int((10 + bar.width - 3) * scale), y: Int((10 + 3) * scale)..<Int((50 - 3) * scale))
        var red = 0
        for x in inside.x {
            for y in inside.y {
                guard let colour = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if colour.redComponent > 0.8 && colour.greenComponent < 0.3 && colour.blueComponent < 0.3 { red += 1 }
            }
        }
        let corner = picture.colorAt(x: Int(3 * scale), y: Int(3 * scale))?.usingColorSpace(.sRGB)

        // Assert
        #expect((corner?.redComponent ?? 0) > 0.8, "the ground is red outside the bar")
        #expect(red == 0, "\(red) points inside the bar show the red under it")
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
