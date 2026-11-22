import AppKit
import FabricComponents
import Testing

/// The quit sheet fits a notification reason that names its affected account and leaves its controls reachable.
@MainActor
struct QuitWarningGalleryTests {
    /// The account identifier can add a line and the same footer stays below it in each appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theQuitWarningFitsItsAccountIdentity(_ appearance: ComponentGalleryAppearance, _ hasIdentifier: Bool) throws {
        // Arrange
        let surface = AppKitFormLayout.sheetContainer(cancel: {})
        let native = try #require(NSAppearance(named: appearance.appearance))
        surface.wantsLayer = true
        native.performAsCurrentDrawingAppearance { surface.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
        let title = NSTextField(labelWithString: "Fabric can’t notify you while it’s closed")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let reason = "Fabric’s background item is switched off, so new messages cannot arrive while Fabric is closed."
        let identifier = "@river:work.example.org"
        let sentence = NSTextField(wrappingLabelWithString: reason + (hasIdentifier ? " This affects \(identifier)." : ""))
        sentence.font = .systemFont(ofSize: 15)
        sentence.preferredMaxLayoutWidth = 432
        let checkbox = NSButton(checkboxWithTitle: "Don’t ask again", target: nil, action: nil)
        let group = AppKitFormLayout.column([sentence, checkbox], spacing: 16)
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        let quit = NSButton(title: "Quit Anyway", target: nil, action: nil)
        let close = NSButton(title: "×", target: nil, action: nil)
        let remedy = NSButton(title: "Open Login Items…", target: nil, action: nil)

        // Act
        AppKitFormLayout.installSheet(in: surface, width: 480, inset: 24, title: title, subtitle: nil, close: close,
                                      body: group, titleGap: 24, notice: nil, leading: nil, actions: [remedy, cancel, quit])
        let size = surface.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in surface })
        try FrameGalleryPicture.write(bitmap, named: "quit-account-warning-\(hasIdentifier)-\(appearance)")
        let rect = sentence.convert(sentence.bounds, to: surface)
        let cellSize = try #require(sentence.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: rect.width, height: 1000)))
        let quitFrame = quit.convert(quit.bounds, to: surface)

        // Assert
        let body = sentence.alignmentRect(forFrame: rect)
        #expect(size.width == 480 && body.minX == 24 && body.maxX <= 456)
        #expect(sentence.stringValue.contains(identifier) == hasIdentifier)
        #expect(rect.height >= cellSize.height && quitFrame.minY > rect.maxY)
        #expect(quitFrame.maxX <= 456 && quitFrame.maxY <= size.height - 24)
    }
}
