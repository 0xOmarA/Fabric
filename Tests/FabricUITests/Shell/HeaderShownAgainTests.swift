import AppKit
import FabricComponents
import FabricCore
@testable import FabricUI
import Testing

/// The conversation header shown again with what it shows already, as the window shows it after every read of the
/// conversation's facts and every trust change of its people (a device query applied with nothing changed, which follows
/// each arriving message, owner's log 2026-11-17): it draws the same pixels and keeps its facepile's view, so nothing in
/// it is cleared and drawn again.
@MainActor
struct HeaderShownAgainTests {
    /// A room's header and a one-to-one conversation's, each shown again with equal content: identical drawings, the
    /// same facepile view.
    @Test(arguments: [false, true])
    func headerShownAgainWithTheSameContentDrawsTheSame(direct: Bool) throws {
        // Arrange
        let content =
            direct
            ? ConversationHeaderContent(
                name: "Ava Chen", kind: .person(.person("@ava:example.org")), star: .off, notEncrypted: false, topic: nil, members: nil,
                alerts: .alerting, tabs: .all, conversation: "!dm", call: .menu(.enabled), callPeer: "Ava Chen")
            : ConversationHeaderViewTests.room("!room")
        let header = ConversationHeaderViewTests.header(showing: content)
        let window = NSWindow(contentRect: header.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = header
        header.layoutSubtreeIfNeeded()
        let before = Self.drawing(of: header)
        let pile = header.facepileBox.contentView?.subviews.map(ObjectIdentifier.init)

        // Act
        header.show(content)
        header.layoutSubtreeIfNeeded()
        let after = Self.drawing(of: header)
        let pileAfter = header.facepileBox.contentView?.subviews.map(ObjectIdentifier.init)
        window.close()

        // Assert
        #expect(!before.bytes.isEmpty)
        #expect(before.bytes == after.bytes)
        #expect(pile == pileAfter)
    }

    /// The header's drawing.
    static func drawing(of view: NSView) -> ProbePixels {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) ?? NSBitmapImageRep()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return ProbePixels(bitmap)
    }
}
