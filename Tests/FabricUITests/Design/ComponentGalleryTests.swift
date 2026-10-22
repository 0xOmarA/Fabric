import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The component gallery (W14.1, DESIGN.md 5.3 set A): every component of W14.1 in every state, rendered offscreen in
/// four appearances with sidecars.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct ComponentGalleryTests {
    /// Every sheet renders in light, dark, high-contrast light and high-contrast dark: a 2x sRGB PNG and a sidecar whose
    /// cells are exactly the states the component's enumerations define, each cell drawing something (more than one
    /// colour inside the component's frame), the appearances differing, Increase Contrast adding the received bubble's
    /// edge, own bubbles carrying their gradient stops, and no window ever shown.
    @Test func componentGalleryRendersEveryStateInFourAppearances() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "gallery")

        // Act
        let renders = try GalleryRenderer.renderAll(into: folder)
        let visible = NSApp?.windows.filter(\.isVisible) ?? []

        // Assert
        #expect(renders.count == GallerySheet.allCases.count * DesignAppearance.allCases.count)
        #expect(visible.isEmpty)
        for render in renders {
            try Self.check(render)
        }
        let corners: [GallerySheet: [UInt32]] = Dictionary(grouping: renders) { (render: GalleryRender) in render.sheet }
            .mapValues { (group: [GalleryRender]) in group.map { Self.colour(in: $0.bitmap, x: 2, y: 2) } }
        for (sheet, colours) in corners {
            #expect(Set(colours.prefix(2)).count == 2, "\(sheet): light and dark draw alike")
        }
        for render in renders where render.sheet == .bubbles {
            let flags = render.sidecar.cells.filter { $0.state.hasPrefix("received-") }.compactMap { $0.views.first?.bubble?.edge }
            #expect(!flags.isEmpty && flags.allSatisfy { $0 == render.appearance.isHighContrast }, "\(render.appearance)")
            let stops = render.sidecar.cells.filter { $0.state.hasPrefix("sent-") }.compactMap { $0.views.first?.bubble?.fillStops }
            #expect(!stops.isEmpty && stops.allSatisfy { $0.count == 2 }, "\(render.appearance)")
        }
    }

    /// One render's files: the PNG exists, is sRGB at the sidecar's scale, the sidecar on disk equals the one returned,
    /// its cells are exactly the sheet's required states, and every cell draws something.
    static func check(_ render: GalleryRender) throws {
        let label = "\(render.sheet.rawValue) \(render.appearance)"
        let data = try Data(contentsOf: render.png)
        let written = try #require(NSBitmapImageRep(data: data), "\(label)")
        #expect(written.colorSpace.colorSpaceModel == NSColorSpace.Model.rgb, "\(label)")
        #expect(written.colorSpace.localizedName?.contains("sRGB") == true, "\(label)")
        #expect(written.pixelsWide == Int(render.sidecar.size.width) * render.sidecar.scale, "\(label)")
        #expect(render.sidecar.scale == 2, "\(label)")
        let decoded = try JSONDecoder().decode(GallerySidecar.self, from: Data(contentsOf: render.sidecarURL))
        #expect(decoded == render.sidecar, "\(label)")
        #expect(decoded.cells.map(\.state) == ComponentGallery.requiredStates(of: render.sheet), "\(label)")
        for cell in decoded.cells {
            let component = try #require(cell.views.first, "\(label) \(cell.state)")
            #expect(distinctColours(in: written, frame: component.frame, scale: decoded.scale) > 1, "\(label) \(cell.state) is blank")
        }
    }

    /// With `FABRIC_DESIGN_RENDERS` naming a folder, the whole gallery is rendered there for the critic (DESIGN.md 5.6);
    /// skipped otherwise.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"] != nil))
    func galleryRendersIntoTheRenderFolder() throws {
        // Arrange
        let folder = URL(filePath: ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"] ?? "", directoryHint: .isDirectory)

        // Act
        let renders = try GalleryRenderer.renderAll(into: folder)

        // Assert
        #expect(renders.count == GallerySheet.allCases.count * DesignAppearance.allCases.count)
    }

    /// How many different colours the bitmap shows inside `frame` (points, y down), sampled every pixel row and column.
    static func distinctColours(in bitmap: NSBitmapImageRep, frame: GallerySidecar.Frame, scale: Int) -> Int {
        var colours: Set<UInt32> = []
        let factor = Double(scale)
        let minX = max(0, Int(frame.x * factor)), maxX = min(bitmap.pixelsWide, Int((frame.x + frame.width) * factor))
        let minY = max(0, Int(frame.y * factor)), maxY = min(bitmap.pixelsHigh, Int((frame.y + frame.height) * factor))
        for y in stride(from: minY, to: maxY, by: 2) {
            for x in stride(from: minX, to: maxX, by: 2) {
                colours.insert(colour(in: bitmap, x: x, y: y))
                if colours.count > 2 {
                    return colours.count
                }
            }
        }
        return colours.count
    }

    /// A pixel's colour as `0xRRGGBB`.
    static func colour(in bitmap: NSBitmapImageRep, x: Int, y: Int) -> UInt32 {
        guard let colour = bitmap.colorAt(x: x, y: y) else {
            return 0
        }
        return SRGBValue(red: colour.redComponent, green: colour.greenComponent, blue: colour.blueComponent).hex
    }
}

/// The unread marks of DESIGN.md C3.
@MainActor
@Suite
struct UnreadMarkTests {
    /// The mark's centre is 19 pt from the row's leading edge (and from the trailing edge right to left), level with
    /// the row's centre; the selected mark is white; each mark meets 3:1 against the sidebar's fallback background and
    /// the selection.
    @Test func unreadMarksSitAtTheirCentreAndMeetContrast() {
        // Arrange
        let mark = UnreadMarkView(mark: .dot)

        // Act
        let leftToRight = UnreadMarkView.frame(rowHeight: 86, rowWidth: 320, layoutDirection: .leftToRight)
        let rightToLeft = UnreadMarkView.frame(rowHeight: 86, rowWidth: 320, layoutDirection: .rightToLeft)
        var ratios: [CGFloat] = []
        for appearance in DesignAppearance.allCases {
            mark.emphasis = .normal
            ratios.append(mark.inkColour(in: appearance).contrast(with: FabricColor.resolved(.overlayOpaque, in: appearance)))
            mark.emphasis = .selected
            ratios.append(mark.inkColour(in: appearance).contrast(with: FabricColor.resolved(.appKit(.systemBlue), in: appearance)))
        }

        // Assert
        #expect(abs(leftToRight.midX - 19) <= 0.5)
        #expect(abs(rightToLeft.midX - (320 - 19)) <= 0.5)
        #expect(leftToRight.midY == 43)
        #expect(mark.inkColour(in: .dark) == SRGBValue(red: 1, green: 1, blue: 1))
        #expect(ratios.allSatisfy { $0 >= 3 }, "\(ratios)")
    }
}
