import AppKit
import FabricComponents
import Testing

/// A synchronous table height commit stays immediate during an animated host layout.
@MainActor
struct RowHeightChangeGalleryTests {
    /// The native table geometry commit suppresses animation only for the changed rows.
    @Test func rowHeightAndTextCommitTogetherWithinAnAnimatedResize() {
        // Arrange
        let top = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 42))
        let bottom = NSView(frame: CGRect(x: 0, y: 42, width: 400, height: 30))
        var changes = 0

        // Act
        NSAnimationContext.runAnimationGroup { enclosing in
            enclosing.duration = 0.25
            enclosing.allowsImplicitAnimation = true
            RowHeightChange.commit {
                #expect(NSAnimationContext.current.duration == 0)
                #expect(!NSAnimationContext.current.allowsImplicitAnimation)
                top.frame.size = CGSize(width: 800, height: 30)
                bottom.frame = CGRect(x: 0, y: top.frame.maxY, width: 800, height: 30)
                changes += 1
            }
            #expect(NSAnimationContext.current.duration == 0.25)
            #expect(NSAnimationContext.current.allowsImplicitAnimation)
        }

        // Assert
        #expect(changes == 1)
        #expect(top.frame.width == bottom.frame.width)
        #expect(top.frame.maxY == bottom.frame.minY)
        #expect(!top.frame.intersects(bottom.frame))
    }
}
