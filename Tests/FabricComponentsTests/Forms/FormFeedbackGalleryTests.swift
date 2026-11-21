import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Pending and refused form rows with and without an available remedy.
@MainActor
struct FormFeedbackGalleryTests {
    /// A pending line has one compact sign with room for its spoken words.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func progressKeepsTheMarkBesideTheSentence(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let mark = NSView()
        let sentence = NSView()
        let native = try #require(NSAppearance(named: appearance.appearance))
        let row = FormFeedbackLine(.progress) {
            Probe(view: mark).frame(width: 14, height: 14)
        } words: {
            Probe(view: sentence).frame(width: 160, height: 19)
        } action: {
            EmptyView()
        }
        let controller = NSHostingController(rootView: row)

        // Act
        let root = controller.view
        root.appearance = native
        root.frame = CGRect(origin: .zero, size: controller.sizeThatFits(in: CGSize(width: 496, height: 40)))
        root.layoutSubtreeIfNeeded()
        let markFrame = mark.convert(mark.bounds, to: root)
        let sentenceFrame = sentence.convert(sentence.bounds, to: root)

        // Assert
        #expect(markFrame.size == CGSize(width: 14, height: 14))
        #expect(sentenceFrame.minX - markFrame.maxX == 8)
        #expect(root.fittingSize.height == 19)
    }

    /// Captures the slot the offscreen form uses.
    private struct Probe: NSViewRepresentable {
        /// The native probe.
        let view: NSView

        /// Inserts the same view the gallery inspects.
        func makeNSView(context: Context) -> NSView { view }

        /// The fixture has no appearance-dependent state itself.
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
