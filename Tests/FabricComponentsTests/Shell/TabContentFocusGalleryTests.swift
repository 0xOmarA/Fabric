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
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 360, height: 120), appearance: .light) { _ in
            let sample = TabContentFocusView()
            sample.wantsLayer = true
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                sample.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            }
            let label = NSTextField(labelWithString: "No files yet")
            label.frame = CGRect(x: 24, y: 46, width: 312, height: 24)
            sample.addSubview(label)
            return sample
        })
        try FrameGalleryPicture.write(bitmap, named: "empty-tab-focus-surface")

        // Assert
        #expect(tookFocus)
        #expect(!joinsLoop)
        #expect(!content.acceptsFirstResponder)
    }
}
