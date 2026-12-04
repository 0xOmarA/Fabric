import AppKit
import FabricComponents
import Testing

/// Checks the composer toolbar components against the editor's measured targets.
@MainActor
struct ComposerToolGalleryTests {
    /// Paints the toolbar, icon action states, and the ready and idle Send faces.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func toolbarKeepsItsMeasuredTargets(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let host = FlippedContainerView()
        let band = ComposerSurfacePlate(radius: ComposerFieldMetrics.radius) { (.windowBackgroundColor, .separatorColor) }
        band.frame = CGRect(origin: .zero, size: CGSize(width: 160, height: ComposerToolbarMetrics.height))
        host.addSubview(band)
        let symbol = NSImage(systemSymbolName: "bold", accessibilityDescription: nil)
        let colours = IconButtonColours(ink: .labelColor, hover: .quaternaryLabelColor, selected: .selectedContentBackgroundColor)
        let selected = IconButtonView(image: symbol, label: "Bold", shape: .composer, colours: colours)
        let hovered = IconButtonView(image: symbol, label: "Bold", shape: .composer, colours: colours)
        let cell = ComposerToolbarMetrics.cell
        for (index, icon) in [selected, hovered].enumerated() {
            icon.frame = CGRect(x: 8 + CGFloat(index) * (cell + 4), y: 6, width: cell, height: cell)
            band.addSubview(icon)
        }
        selected.isOn = true
        selected.isUnderlined = true
        hovered.setHovered(true, animated: false)
        let plane = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil).map { ComposerSendAction.rightPointingPlane($0) }
        let idle = ComposerSendAction(image: plane, label: "Send") { _, _, _ in ContentButtonColours(fill: nil, ink: .secondaryLabelColor) }
        let ready = ComposerSendAction(image: plane, label: "Send") { _, ready, _ in
            ContentButtonColours(fill: ready ? .systemGreen : nil, ink: .white)
        }
        for (index, send) in [idle, ready].enumerated() {
            send.frame = CGRect(origin: CGPoint(x: 76 + CGFloat(index) * 40, y: 6), size: send.intrinsicContentSize)
            band.addSubview(send)
        }
        ready.isTinted = true
        let metrics = ContentButtonMetrics(
            height: ComposerTextActionMetrics.height, radius: ComposerTextActionMetrics.height / 2,
            padding: ComposerTextActionMetrics.capsulePadding, outlineWidth: ComposerFieldMetrics.edge)
        let barAction = ContentButtonView(.title("Open", .systemFont(ofSize: ComposerTextActionMetrics.titleSize)), metrics: metrics) { _, _, _ in
            ContentButtonColours(fill: .controlBackgroundColor, ink: .labelColor, edge: .separatorColor)
        }
        barAction.frame = CGRect(origin: CGPoint(x: 8, y: 44), size: barAction.intrinsicContentSize)
        host.addSubview(barAction)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: band.frame.width, height: 80), appearance: appearance) { _ in host })
        try writeComponentGallery(bitmap, named: "toolbar-\(appearance)")

        // Assert
        #expect(host.isFlipped && band.isFlipped)
        #expect(selected.frame.size == CGSize(width: 28, height: 28))
        #expect(ready.frame.size == CGSize(width: 32, height: 28))
        #expect(barAction.frame.height == 28)
        #expect(!idle.isAccessibilityEnabled() && ready.isAccessibilityEnabled())
        #expect(!ready.acceptsFirstMouse(for: nil))
    }
}

/// Writes an offscreen capture outside the test runner's temporary directory when requested.
@MainActor
func writeComponentGallery(_ pixels: NSBitmapImageRep, named name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY"] else { return }
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let png = try #require(pixels.representation(using: .png, properties: [:]))
    try png.write(to: directory.appendingPathComponent(name).appendingPathExtension("png"))
}
