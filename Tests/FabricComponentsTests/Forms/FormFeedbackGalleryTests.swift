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

    /// Verification and Settings keep refusal explanations readable with and without a native retry.
    @Test(arguments: ComponentGalleryAppearance.allCases, [140, 300])
    func refusalKeepsTheExplanationReadable(appearance: ComponentGalleryAppearance, width: Int) throws {
        // Arrange
        let line = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) ?? NSImage()
        let arrow = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil) ?? NSImage()
        let row = VStack(alignment: .leading, spacing: 12) {
            FormRefusalLine("The camera could not be started for verification.", symbol: "exclamationmark.triangle")
            InlineNoticeField(tint: .secondary, symbol: line, retry: FormFeedbackRetry("Try Again", symbol: arrow) {}) {
                Text("Settings could not be loaded.")
            }
        }
        .frame(width: CGFloat(width), alignment: .leading)
        let controller = NSHostingController(rootView: row)
        let native = try #require(NSAppearance(named: appearance.appearance))
        controller.view.appearance = native
        let size = controller.sizeThatFits(in: CGSize(width: CGFloat(width), height: 120))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in controller.view })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("verification-refusal-\(appearance)-\(width).png")
            try png.write(to: url)
        }

        // Assert
        #expect(bitmap.pixelsWide == width * 2)
        #expect(bitmap.pixelsHigh > (width == 140 ? 40 : 20))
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
