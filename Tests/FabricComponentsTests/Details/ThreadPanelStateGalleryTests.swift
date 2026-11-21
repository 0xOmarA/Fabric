import AppKit
import FabricComponents
import Testing

/// The state body places feedback against C54's conversation margins at the card's actual width.
@MainActor
struct ThreadPanelStateGalleryTests {
    /// The empty wait shows nothing. The static placeholder fills its slot and then gives way to a single reason.
    @Test(arguments: [280.0, 520.0], ComponentGalleryAppearance.allCases)
    func feedbackReplacesTheWaitingField(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let state = ThreadPanelState(inset: 20)
        let size = CGSize(width: width, height: 96)
        state.frame.size = size
        let skeleton = SkeletonPlaceholderView(
            shapes: [SkeletonPlaceholderShape(frame: CGRect(x: 0, y: 0, width: 32, height: 32), radius: 6)],
            fade: .none, label: "Loading thread", frame: .zero, ink: { _ in .gray })
        let reason = NSTextField(labelWithString: "The server is unavailable.")
        reason.textColor = DetailsGalleryPictures.palette(appearance).ink

        // Act
        let waiting = state.subviews.isEmpty
        state.show(skeleton) { _ in 32 }
        state.layout()
        let skeletonFrame = skeleton.frame
        state.show(reason) { _ in reason.fittingSize.height }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(state, size: size, appearance: appearance)
        })

        try DetailsGalleryPictures.write(bitmap, named: "thread-failure-\(Int(width))", appearance: appearance)

        // Assert
        #expect(waiting)
        #expect(skeletonFrame == CGRect(x: 20, y: 20, width: width - 40, height: 32))
        #expect(!state.subviews.contains { $0 === skeleton })
        #expect(state.subviews == [reason])
        #expect(reason.frame.origin == CGPoint(x: 20, y: 20))
        #expect(reason.frame.width == CGFloat(width) - 40)
        #expect(bitmap.pixelsWide == Int(width) * 2)
    }
}
