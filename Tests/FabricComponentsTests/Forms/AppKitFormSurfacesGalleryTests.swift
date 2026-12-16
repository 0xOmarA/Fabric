import AppKit
import FabricComponents
import FabricTestViews
import Testing

@MainActor
struct AppKitFormSurfacesGalleryTests {
    /// Reduced Transparency replaces the glass, while system and opaque variants keep the same hit-free capsule.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func toastRetainsItsWordsInBothMaterials(appearance: ComponentGalleryAppearance, opaque: Bool) throws {
        _ = NSApplication.shared
        let native = try #require(NSAppearance(named: appearance.appearance))
        let material: AppKitToastView.Material = opaque
            ? .opaque(palette: { _ in (.windowBackgroundColor, .separatorColor) })
            : .glass
        let toast = AppKitToastView(text: "Link copied", font: .systemFont(ofSize: 13, weight: .semibold),
                                   image: NSImage(systemSymbolName: "link", accessibilityDescription: nil), ink: .labelColor,
                                   material: material, initialAppearance: native)

        let board = NSView()
        let measure = CGSize(width: toast.frame.width + 32, height: toast.frame.height + 32)
        toast.setFrameOrigin(CGPoint(x: 16, y: 16))
        board.addSubview(toast)
        let bitmap = try #require(ComponentGallery.bitmap(size: measure, appearance: appearance) { _ in
            FormGalleryBackdrop.show(behind: board, appearance: appearance)
            return board
        })
        try GalleryOutput.frames.save(bitmap, as: "appkit-toast-\(appearance)-\(opaque)")

        #expect(toast.label.stringValue == "Link copied" && toast.frame.height == 28)
        #expect(!toast.acceptsFirstResponder)
        #expect((toast.capsule is NSGlassEffectView) == !opaque)
        if opaque {
            let capturedEdge = toast.capsule.layer?.sublayers?.compactMap { $0 as? ComponentInsideEdgeLayer }.first
            let edge = try #require(capturedEdge)
            #expect(edge.frame == toast.capsule.bounds)
        }
    }
}
