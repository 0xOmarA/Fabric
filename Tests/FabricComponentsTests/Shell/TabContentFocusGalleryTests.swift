import AppKit
import FabricComponents
import Testing

/// An empty Files or Pins tab can take focus while keeping the next Tab stop available to its controls.
@MainActor
struct TabContentFocusGalleryTests {
    /// Only a visible content surface accepts the window's deliberate focus transfer.
    @Test func theVisibleContentFallbackTakesFocusWithoutAddingATabStop() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = TabContentFocusView(frame: try #require(window.contentView?.bounds))
        window.contentView?.addSubview(content)

        // Act
        let tookFocus = window.makeFirstResponder(content) && window.firstResponder === content
        let joinsLoop = content.canBecomeKeyView
        content.isHidden = true

        // Assert
        #expect(tookFocus)
        #expect(!joinsLoop)
        #expect(!content.acceptsFirstResponder)
    }
}
