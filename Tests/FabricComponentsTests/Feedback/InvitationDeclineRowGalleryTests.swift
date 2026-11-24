import AppKit
import FabricComponents
import Testing

/// The existing sidebar slots fit an invitation's pending or refused mark without covering its title or dot.
@MainActor
struct InvitationDeclineRowGalleryTests {
    /// Pending and refused states remain readable at the compact list measure.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func invitationMarksFitTheCompactSidebar(_ appearance: ComponentGalleryAppearance, _ refused: Bool) throws {
        // Arrange
        let size = CGSize(width: 256, height: 28)
        let bounds = CGRect(origin: .zero, size: size)
        let native = try #require(NSAppearance(named: appearance.appearance))
        let root = NSView(frame: bounds)
        root.wantsLayer = true
        native.performAsCurrentDrawingAppearance { root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
        let title = NSTextField(labelWithString: "Garden Club")
        title.font = .systemFont(ofSize: 13)
        let identifier = NSTextField(labelWithString: "@river:example.org")
        identifier.font = .systemFont(ofSize: 11)
        identifier.textColor = .secondaryLabelColor
        let mark = NSImageView(image: NSImage(systemSymbolName: refused ? "exclamationmark.triangle" : "clock", accessibilityDescription: nil) ?? NSImage())
        mark.contentTintColor = .secondaryLabelColor
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dot.layer?.cornerRadius = 3

        // Act
        var trailing = TrailingListRowLayout(in: bounds, inset: 16)
        dot.frame = trailing.reserve(width: 6, gap: 4, y: 11, height: 6)
        mark.frame = trailing.reserve(width: 13, gap: 4, y: 7.5, height: 13)
        title.frame = CGRect(x: 20, y: 6, width: 90, height: 16)
        identifier.frame = CGRect(x: 111, y: 6, width: trailing.leading + trailing.available - 111, height: 16)
        for part in [title, identifier, mark, dot] as [NSView] { root.addSubview(part) }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try FrameGalleryPicture.write(bitmap, named: "invitation-decline-row-\(refused)-\(appearance)")

        // Assert
        #expect(identifier.frame.maxX + 4 == mark.frame.minX)
        #expect(mark.frame.maxX + 4 == dot.frame.minX && dot.frame.maxX == size.width - 16)
        #expect(mark.frame.midY == dot.frame.midY && mark.image != nil)
    }
}
