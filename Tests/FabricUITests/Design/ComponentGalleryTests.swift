import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The component gallery (W14.1, DESIGN.md 5.3 set A): every component of W14.1 in every state, laid out offscreen in
/// four appearances with sidecars (checked without drawing), drawn in memory one sheet and appearance at a time, and
/// written as files once; the full set of files is written only by the opt-in `galleryRendersIntoTheRenderFolder`.
@MainActor
@Suite(.scratchDirectory)
struct ComponentGalleryTests {
    /// Laid out in `appearance` and described without drawing, a sheet's sidecar holds exactly the states its
    /// component's enumerations define, each with its component, at scale 2 in whole points, and no layout shows its
    /// window; on the field sheet the field records the theme, its glow count (two in dark, none in light, none for the
    /// flat form) and its veil; on the colour sheet every swatch fills with its role's resolved value (5.4 step 6).
    @Test(arguments: GallerySheet.allCases, DesignAppearance.allCases)
    func gallerySidecarHoldsEveryStateWithItsEdgesFillsAndSwatches(sheet: GallerySheet, appearance: DesignAppearance) throws {
        // Arrange
        let required = ComponentGallery.requiredStates(of: sheet)

        // Act
        let sidecar = try GalleryRenderer.sidecar(of: sheet, appearance: appearance)

        // Assert
        #expect(sidecar.cells.map(\.state) == required)
        #expect(sidecar.scale == 2 && sidecar.sheet == sheet.rawValue && sidecar.appearance == appearance.rawValue)
        #expect(sidecar.size.width == sidecar.size.width.rounded() && sidecar.size.height == sidecar.size.height.rounded(), "\(sidecar.size)")
        #expect(sidecar.cells.allSatisfy { !$0.views.isEmpty })
        switch sheet {
        case .fieldAndCards: Self.checkField(sidecar, in: appearance)
        case .colours: try Self.checkSwatches(sidecar, in: appearance)
        default: break
        }
    }

    /// The field sheet's records in `appearance`.
    static func checkField(_ sidecar: GallerySidecar, in appearance: DesignAppearance) {
        func field(_ state: String) -> GallerySidecar.FieldRecord? {
            sidecar.cells.first { $0.state == state }?.views.compactMap(\.field).first
        }
        let lifts = appearance == .dark ? 2 : 0
        #expect(field("field-floating") == GallerySidecar.FieldRecord(theme: "Aubergine", glows: lifts, veil: false, flat: appearance.isHighContrast))
        #expect(field("field-reduce-transparency")?.glows == 0 && field("field-reduce-transparency")?.flat == true)
        #expect(field("field-inactive")?.veil == true)
    }

    /// Every colour swatch fills with its role's value in `appearance`, the accent pinned to Fabric's asset values as
    /// every render pins it.
    static func checkSwatches(_ sidecar: GallerySidecar, in appearance: DesignAppearance) throws {
        for role in ColourRole.allCases {
            let cell = try #require(sidecar.cells.first { $0.state == role.rawValue })
            let expected = FabricColor.$accentSource.withValue(.multicolor) { FabricColor.resolved(role, in: appearance) }
            let fill = cell.views.first?.colours.first { $0.hasPrefix("background ") }
            #expect(fill == "background " + Self.hex(expected), "\(role)")
        }
    }

    /// Drawn one band at a time in memory, each cell of every sheet draws something over its surface (more than one
    /// colour inside its component), the band takes whole rows within its height, and the sheet's background in the
    /// band's corners is `cardBackground` of the appearance.
    @Test(arguments: GalleryRenderCase.all)
    func everyGalleryCellDrawsOverItsAppearancesBackground(of render: GalleryRenderCase) throws {
        // Arrange
        let background = FabricColor.resolved(.cardBackground, in: render.appearance)

        // Act
        let drawing = try GalleryRenderer.draw(render.sheet, appearance: render.appearance, band: render.band)
        let grid = try PixelGrid(drawing.bitmap)

        // Assert
        let region = drawing.region
        #expect(GalleryBand.regions(in: drawing.sidecar).count == GalleryRenderCase.bands(of: render.sheet), "\(render.sheet) changed its number of bands")
        let cells = drawing.sidecar.cells.filter { region.contains(CGPoint(x: $0.frame.x, y: $0.frame.y)) }
        #expect(!cells.isEmpty)
        #expect(region.height <= GalleryBand.maximumHeight || Set(cells.map(\.frame.y)).count == 1, "\(region)")
        #expect(grid.width == Int(region.width) * 2 && grid.height == Int(region.height) * 2, "\(region): \(grid.width) x \(grid.height) pixels")
        for corner in [grid[x: 2, y: 2], grid[x: grid.width - 3, y: grid.height - 3]] {
            #expect(corner.deltaE(to: background) < 1, "corner #\(String(corner.hex, radix: 16))")
        }
        for cell in cells {
            let component = try #require(cell.views.first, "\(cell.state)")
            let frame = GallerySidecar.Frame(
                CGRect(x: component.frame.x - region.minX, y: component.frame.y - region.minY, width: component.frame.width, height: component.frame.height))
            #expect(Self.distinctColours(in: grid, frame: frame, scale: 2) > 1, "\(cell.state) is blank")
        }
    }

    /// One render written to disk: `<folder>/gallery/<sheet>.<appearance>.<contrast>.<width>x<height>` with `.png` and
    /// `.json` and nothing else; the PNG is RGB in sRGB at the sidecar's scale of 2 and holds exactly the drawn pixels;
    /// the sidecar on disk decodes to the one returned.
    @Test func galleryFileIsAnSRGBPNGAtScaleTwoBesideItsSidecar() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "gallery-file")
        let drawing = try GalleryRenderer.draw(.inlineErrorLine, appearance: .highContrastDark)

        // Act
        let render = try GalleryRenderer.write(drawing, into: folder)

        // Assert
        let size = drawing.sidecar.size
        let stem = "inline-error-line.dark.high.\(Int(size.width))x\(Int(size.height))"
        let gallery = folder.appending(path: "gallery", directoryHint: .isDirectory)
        #expect(render.png == gallery.appending(path: stem + ".png") && render.sidecarURL == gallery.appending(path: stem + ".json"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: gallery.path(percentEncoded: false)).sorted() == [stem + ".json", stem + ".png"])
        let written = try #require(NSBitmapImageRep(data: Data(contentsOf: render.png)))
        #expect(written.colorSpace.colorSpaceModel == NSColorSpace.Model.rgb)
        #expect(written.colorSpace.localizedName?.contains("sRGB") == true, "\(written.colorSpace)")
        #expect(render.sidecar.scale == 2)
        #expect(written.pixelsWide == Int(size.width) * render.sidecar.scale && written.pixelsHigh == Int(size.height) * render.sidecar.scale)
        #expect(try PixelGrid(written) == PixelGrid(drawing.bitmap))
        let decoded = try JSONDecoder().decode(GallerySidecar.self, from: Data(contentsOf: render.sidecarURL))
        #expect(decoded == drawing.sidecar)
    }

    /// A band of the typography sheet, drawn with the views outside it hidden, holds exactly the whole sheet's drawing
    /// in its rows, for every band: the bands tile the sheet and stack into the whole drawing.
    @Test(arguments: GalleryRenderCase.all.filter { $0.sheet == .typography && $0.appearance == .highContrastDark })
    func galleryBandsStackIntoTheWholeSheet(of render: GalleryRenderCase) throws {
        // Arrange
        let whole = try PixelGrid(GalleryRenderer.draw(render.sheet, appearance: render.appearance).bitmap)

        // Act
        let drawing = try GalleryRenderer.draw(render.sheet, appearance: render.appearance, band: render.band)

        // Assert
        let region = drawing.region
        #expect(region.height > 0 && region.minX == 0 && Int(region.width) * 2 == whole.width, "\(region)")
        let rows = whole.cropped(x: 0, y: Int(region.minY) * 2, width: whole.width, height: Int(region.height) * 2)
        #expect(rows != nil, "\(region) in \(whole.height / 2) pt")
        #expect(try PixelGrid(drawing.bitmap) == rows)
    }

    /// On the avatar sheet, whose marks, badges and cut-outs overhang their tiles, every band drawn with the views
    /// outside it hidden holds exactly what the same rectangle holds with every view drawing: nothing of a hidden row
    /// reaches into the band.
    @Test(arguments: GalleryRenderCase.all.filter { $0.sheet == .avatars && $0.appearance == .highContrastDark })
    func galleryBandHidesNothingThatDrawsIntoIt(of render: GalleryRenderCase) throws {
        // Arrange
        let sheet = render.sheet, appearance = render.appearance

        // Act
        let comparison = try GalleryRenderer.drawBandBothWays(sheet, appearance: appearance, band: render.band)

        // Assert
        let region = comparison.band.region
        #expect(region == render.band.region(in: comparison.band.sidecar), "\(region)")
        let hidden = try PixelGrid(comparison.band.bitmap), everyView = try PixelGrid(comparison.everyView)
        #expect(hidden.width == Int(region.width) * 2 && hidden.height == Int(region.height) * 2, "\(region): \(hidden.width) x \(hidden.height) pixels")
        #expect(hidden == everyView)
    }

    /// The bands cut a sheet at row tops, top to bottom without gaps or overlaps: each takes as many whole rows as fit
    /// in `GalleryBand.maximumHeight` (600 pt), a row taller than that is a band alone, a sheet no taller is one band,
    /// and a band past the last has no region.
    @Test(arguments: BandSheet.allCases)
    nonisolated func galleryBandsCutTheSheetAtRowsWithinTheirHeight(of sheet: BandSheet) throws {
        // Arrange
        let sidecar = try sheet.sidecar()

        // Act
        let regions = GalleryBand.regions(in: sidecar)
        let past = try #require(GalleryBand(index: regions.count)).region(in: sidecar)

        // Assert
        #expect(regions.map { [$0.minY, $0.maxY] } == sheet.cuts, "\(regions)")
        #expect(regions.allSatisfy { $0.minX == 0 && $0.width == 960 })
        #expect(past == nil)
        #expect(GalleryBand(index: -1) == nil)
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

    /// How many different colours the grid shows inside `frame` (points, y down), sampled every second pixel row and
    /// column, counting no further than three.
    static func distinctColours(in grid: PixelGrid, frame: GallerySidecar.Frame, scale: Int) -> Int {
        var seen: Set<UInt32> = []
        let minX = Int(frame.x * Double(scale)), minY = Int(frame.y * Double(scale))
        let maxX = Int((frame.x + frame.width) * Double(scale)), maxY = Int((frame.y + frame.height) * Double(scale))
        for y in stride(from: max(0, minY), to: min(grid.height, maxY), by: 2) {
            for x in stride(from: max(0, minX), to: min(grid.width, maxX), by: 2) {
                seen.insert(grid[x: x, y: y].hex)
                if seen.count > 2 {
                    return seen.count
                }
            }
        }
        return seen.count
    }

    /// `RRGGBBAA` of a value, as the sidecar writes it.
    static func hex(_ value: SRGBValue) -> String {
        let alpha = UInt32(max(0, min(255, (value.alpha * 255).rounded())))
        let rgb = String(value.hex, radix: 16, uppercase: true), alphaHex = String(alpha, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 6 - rgb.count)) + rgb + String(repeating: "0", count: max(0, 2 - alphaHex.count)) + alphaHex
    }
}

/// One band of one sheet in one appearance, as a parameterized render test's argument.
struct GalleryRenderCase: Sendable, CustomTestStringConvertible {
    /// Every band of every sheet in every appearance.
    static let all = GallerySheet.allCases.flatMap { sheet in
        DesignAppearance.allCases.flatMap { appearance in
            (0..<bands(of: sheet)).compactMap { GalleryBand(index: $0) }.map { GalleryRenderCase(sheet: sheet, appearance: appearance, band: $0) }
        }
    }

    /// The sheet.
    let sheet: GallerySheet
    /// The appearance.
    let appearance: DesignAppearance
    /// The band drawn.
    let band: GalleryBand

    /// The case as test reports name it.
    var testDescription: String {
        "\(sheet.rawValue) \(appearance.rawValue) \(band)"
    }

    /// How many bands `sheet` is drawn in (`GalleryBand.regions(in:)`), so the cases of every band exist before any
    /// sheet is laid out; a render case fails when a sheet's layout gives it another number. The colours and symbols
    /// sheets draw one cell per role or symbol, so theirs follow from those lists and a new role or symbol needs no
    /// change here.
    static func bands(of sheet: GallerySheet) -> Int {
        switch sheet {
        case .avatars: 6
        case .marks: 3
        case .avatarGroups, .localNotices, .toasts, .inlineErrorLine: 1
        case .fieldAndCards: 3
        case .banners: 2
        case .states: 6
        case .sheets: 2
        case .preferencesRows: 6
        case .typography: 11
        case .colours: bands(ofSmallCells: ColourRole.allCases.count + ThemeColourRole.allCases.count)
        case .symbols: bands(ofSmallCells: SymbolName.allCases.count)
        }
    }

    /// How many bands a sheet of `count` cells is drawn in whose components are 28 pt tall (a 64 x 28 pt colour swatch,
    /// a 28 pt symbol): two to a row (a cell is 310 pt wide in the 960 pt sheet, 12 pt padding around and between),
    /// each row 68 pt tall (the component, its 16 pt caption and 12 pt padding above and below) and 12 pt below the
    /// last, cut by `GalleryBand.regions(in:)` itself. A layout that places these cells otherwise changes the cut, and
    /// its render cases fail.
    static func bands(ofSmallCells count: Int) -> Int {
        let rows = (count + 1) / 2
        let tops = (0..<rows).map { 12 + Double($0) * 80 }
        guard let sidecar = try? BandSheet.sidecar(tops: tops, height: 12 + Double(rows) * 80) else {
            return 0
        }
        return GalleryBand.regions(in: sidecar).count
    }
}

/// A sheet of made-up rows for the band cuts: its cells' tops and its height, and the cuts `GalleryBand` must make.
enum BandSheet: CaseIterable, Sendable {
    /// Rows 250 pt apart: two to a band.
    case evenRows
    /// A 712 pt row between short ones: a band alone.
    case tallRow
    /// A sheet of 590 pt: one band.
    case short
    /// Cells at fractional tops in two columns: cut at the tops rounded down, each row once.
    case fractionalTops

    /// The tops of the sheet's cells, in points from its top.
    var tops: [Double] {
        switch self {
        case .evenRows: [12, 262, 512, 762, 1012]
        case .tallRow: [12, 112, 824, 924]
        case .short: [12, 300]
        case .fractionalTops: [12, 12, 401.5, 401.5, 790.75]
        }
    }

    /// The sheet's height in points.
    var height: Double {
        switch self {
        case .evenRows: 1274
        case .tallRow: 1036
        case .short: 590
        case .fractionalTops: 1100.5
        }
    }

    /// The top and bottom of every band the sheet must be cut into.
    var cuts: [[CGFloat]] {
        switch self {
        case .evenRows: [[0, 512], [512, 1012], [1012, 1274]]
        case .tallRow: [[0, 112], [112, 824], [824, 1036]]
        case .short: [[0, 590]]
        case .fractionalTops: [[0, 401], [401, 790], [790, 1100.5]]
        }
    }

    /// A 960 pt wide sidecar of the sheet: one 60 pt tall cell at each top, without views, as a render's JSON holds it.
    func sidecar() throws -> GallerySidecar {
        try Self.sidecar(tops: tops, height: height)
    }

    /// A 960 pt wide sheet `height` points tall with one 60 pt tall cell at each of `tops`, alternating between the
    /// two columns, without views, as a render's JSON holds it.
    static func sidecar(tops: [Double], height: Double) throws -> GallerySidecar {
        let cells = tops.enumerated().map { index, top in
            #"{"state":"cell-\#(index)","frame":{"x":\#(index % 2 == 0 ? 12 : 334),"y":\#(top),"width":310,"height":60},"views":[]}"#
        }
        let json = #"{"sheet":"bands","appearance":"dark","scale":2,"size":{"width":960,"height":\#(height)},"#
            + #""options":{"transparency":"standard","contrast":"standard","motion":"standard","differentiation":"standard"},"#
            + #""cells":[\#(cells.joined(separator: ","))]}"#
        return try JSONDecoder().decode(GallerySidecar.self, from: Data(json.utf8))
    }
}
