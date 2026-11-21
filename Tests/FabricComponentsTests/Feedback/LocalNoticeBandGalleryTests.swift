import AppKit
import FabricComponents
import Testing

/// The C47 private and shared notice at each standard and increased contrast appearance.
@MainActor
struct LocalNoticeBandGalleryTests {
    /// A private notice is the only version that shows an eye.
    enum Visibility: CaseIterable, Sendable {
        /// An identity change only the current person sees.
        case privateNotice
        /// An incoming request attributed to the sender.
        case verificationRequest
    }

    /// The notice stays on the message columns and leaves Return to the composer.
    @Test(arguments: Visibility.allCases, ComponentGalleryAppearance.allCases)
    func noticeKeepsPrivacyLabelAndBottomRemedies(_ access: Visibility, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let visibility = NSTextField(labelWithString: access == .privateNotice ? "Only visible to you" : "Verification request · 9:41 AM")
        let title = NSTextField(wrappingLabelWithString: "Verification is available for this conversation.")
        let detail = access == .privateNotice ? NSTextField(wrappingLabelWithString: "You can confirm the new identity from this message.") : nil
        let artwork = try #require(NSImage(systemSymbolName: "lock.shield", accessibilityDescription: nil))
        let eye = access == .privateNotice ? NSImage(systemSymbolName: "eye", accessibilityDescription: nil) : nil
        let dismiss = NSButton(title: "Not Now", target: nil, action: nil)
        let verify = NSButton(title: "Verify…", target: nil, action: nil)
        verify.keyEquivalent = "\r"
        dismiss.sizeToFit()
        verify.sizeToFit()
        let edgeColor: NSColor? = appearance == .increasedLight || appearance == .increasedDark ? .black : nil
        let notice = LocalNoticeBand(
            visibility: visibility, sentence: title, detail: detail, buttons: [dismiss, verify], symbol: artwork, eye: eye, margin: 20, avatarGap: 8,
            look: { _ in .init(fill: .windowBackgroundColor, tile: .controlBackgroundColor, glyph: .secondaryLabelColor, edge: edgeColor) })

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 620, height: 136), appearance: appearance) { _ in notice })
        let edges = notice.layer?.sublayers?.filter { $0.frame.height == 1 && $0.frame.width == 620 } ?? []
        let lastLine = detail ?? title

        // Assert
        #expect(bitmap.pixelsWide == 1240)
        #expect((notice.eye != nil) == (access == .privateNotice))
        #expect(notice.accessibilityLabel() == visibility.stringValue + ", " + title.stringValue)
        #expect(notice.tile.frame == CGRect(x: 20, y: 8, width: 36, height: 36))
        #expect(title.frame.minX == 64)
        #expect(visibility.frame.minX == (access == .privateNotice ? 80 : 64))
        #expect(notice.buttons.map(\.title) == ["Not Now", "Verify…"])
        #expect(notice.buttons.allSatisfy { $0.keyEquivalent.isEmpty })
        #expect(dismiss.frame.minY == lastLine.frame.maxY + 8 && verify.frame.minX == dismiss.frame.maxX + 8)
        #expect(notice.contentHeight == verify.frame.maxY + 8)
        #expect(edges.count == (edgeColor == nil ? 0 : 2))
    }
}
