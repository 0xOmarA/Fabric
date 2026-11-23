import AppKit
import FabricComponents
import Testing

/// Native form surfaces keep the C67 card, sheet radio tabs and reduced transparency confirmation.
@MainActor
struct AppKitFormSurfacesGalleryTests {
    /// Stacked and inline fields share one edged card where every next row starts lower.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func cardFitsInlineAndStackedRows(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let byline = FlippedFormDocumentView()
        byline.addSubview(NSTextField(labelWithString: "Topic"))
        byline.addSubview(NSTextField(labelWithString: "Weekly design review"))
        let value = FlippedFormDocumentView()
        value.addSubview(NSTextField(labelWithString: "Local time"))
        value.addSubview(NSTextField(labelWithString: "4:12 PM"))
        let card = AppKitContentCardView(
            rows: [.init(style: .labelAndValue, view: byline), .init(style: .inline, view: value)],
            width: 420, radius: 12
        ) { _ in (.windowBackgroundColor, .separatorColor) }
        card.layout()

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: card.frame.size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(bitmap, named: "appkit-form-card-\(appearance)")

        // Assert
        #expect(card.rowViews == [byline, value])
        #expect(byline.frame.minY == 0 && value.frame.minY == byline.frame.maxY)
        #expect(value.frame.height == 44 && card.frame.height == value.frame.maxY)
        let capturedEdge = card.layer?.sublayers?.compactMap { $0 as? ComponentInsideEdgeLayer }.first
        let edge = try #require(capturedEdge)
        #expect(card.layer?.cornerRadius == 12 && edge.frame == card.bounds)
    }

    /// The underline stays the same thickness and follows the selected radio when the window loses key.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func tabsUseTheirKeyAppearance(appearance: ComponentGalleryAppearance, key: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let tabs = AppKitSheetTabsView(titles: ["About", "Members", "Settings"], selected: 1,
                                      titleAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)],
                                      geometry: (20, 2, 1)) { _, active in
            TabStripColours(rest: .secondaryLabelColor, selected: .labelColor, underline: active ? .systemBlue : .systemGray)
        }
        tabs.isKeyAppearance = key

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: tabs.frame.size, appearance: appearance) { _ in
            FormGalleryBackdrop.show(behind: tabs, appearance: appearance)
            return tabs
        })
        try FrameGalleryPicture.write(bitmap, named: "appkit-sheet-tabs-\(appearance)-\(key)")

        // Assert
        let capturedLine = tabs.layer?.sublayers?.first { $0.frame.height == 2 }
        let line = try #require(capturedLine)
        #expect(tabs.tabs.filter { $0.state == .on }.map(\.title) == ["Members"])
        #expect(tabs.tabs[1].cell?.accessibilityRole() == .radioButton)
        #expect(line.frame.minX == tabs.tabs[1].frame.minX && line.frame.maxY == tabs.bounds.maxY)
    }

    /// Reduced Transparency replaces the glass, while system and opaque variants keep the same hit-free capsule.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func toastRetainsItsWordsInBothMaterials(appearance: ComponentGalleryAppearance, opaque: Bool) throws {
        // Arrange
        _ = NSApplication.shared
        let native = try #require(NSAppearance(named: appearance.appearance))
        let material: AppKitToastView.Material = opaque
            ? .opaque(palette: { _ in (.windowBackgroundColor, .separatorColor) })
            : .glass
        let toast = AppKitToastView(text: "Link copied", font: .systemFont(ofSize: 13, weight: .semibold),
                                   image: NSImage(systemSymbolName: "link", accessibilityDescription: nil), ink: .labelColor,
                                   material: material, initialAppearance: native)

        // Act
        let board = NSView()
        let measure = CGSize(width: toast.frame.width + 32, height: toast.frame.height + 32)
        toast.setFrameOrigin(CGPoint(x: 16, y: 16))
        board.addSubview(toast)
        let bitmap = try #require(ComponentGallery.bitmap(size: measure, appearance: appearance) { _ in
            FormGalleryBackdrop.show(behind: board, appearance: appearance)
            return board
        })
        try FrameGalleryPicture.write(bitmap, named: "appkit-toast-\(appearance)-\(opaque)")

        // Assert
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
