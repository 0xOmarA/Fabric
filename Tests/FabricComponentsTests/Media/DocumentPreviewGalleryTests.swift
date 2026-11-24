import AppKit
import FabricComponents
import Testing

/// The system document surface and the three phases the app gives it.
@MainActor
@Suite(.serialized)
struct DocumentPreviewGalleryTests {
    /// Only the waiting mark or the native document renderer is shown.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func phasesKeepTheirGeometry(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let pane = DocumentPreviewPane(preview: NSView(), waiting: "Loading file", reducesMotion: { true })
        let frame = CGRect(x: 0, y: 0, width: 720, height: 540)
        let phases: [DocumentPreviewPane.Phase] = [.loading(showProgress: false), .loading(showProgress: true), .ready, .unavailable]

        // Act
        let captures = try phases.map { phase in
            pane.update(phase)
            let bitmap = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in pane })
            return (phase: phase, drawing: bitmap, previewHidden: pane.preview.isHidden, progressHidden: pane.progress.isHidden)
        }

        // Assert
        #expect(pane.preview.frame == frame)
        #expect(pane.progress.frame == CGRect(x: 352, y: 262, width: 16, height: 16))
        for capture in captures {
            #expect(capture.drawing.size == frame.size)
            #expect(capture.progressHidden == (capture.phase != .loading(showProgress: true)))
            #expect(capture.previewHidden == (capture.phase == .loading(showProgress: true) || capture.phase == .loading(showProgress: false)))
        }
    }
}
