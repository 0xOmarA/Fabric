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
    /// window (the renderer refuses one that does). On the bubble sheet every two-sided variant is laid out on both
    /// sides, Increase Contrast adds the edge to received bubbles, received photos and cards and to nothing of one's
    /// own, and own bubbles carry their two gradient stops; on the state sheet the bubbles record their selection and
    /// waiting state, a waiting bubble faded as a whole (0.6, 0.8 under Increase Contrast); on the colour sheet every
    /// swatch names the role it paints with its resolved colour (5.4 step 6).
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
        case .bubbles: Self.checkBubbles(sidecar, in: appearance)
        case .bubbleStates: try Self.checkBubbleStates(sidecar, in: appearance)
        case .colours: try Self.checkSwatches(sidecar, in: appearance)
        default: break
        }
    }

    /// The bubble sheet's edges, sides and gradient stops in `appearance`.
    static func checkBubbles(_ sidecar: GallerySidecar, in appearance: DesignAppearance) {
        let edged = ["received-", "card-", "media-received-"], never = ["sent-", "plain-", "media-sent-", "bare-"]
        let flags = sidecar.cells.filter { cell in edged.contains { cell.state.hasPrefix($0) } }.compactMap { $0.views.first?.bubble?.edge }
        let plain = sidecar.cells.filter { cell in never.contains { cell.state.hasPrefix($0) } }.compactMap { $0.views.first?.bubble?.edge }
        #expect(flags.count == 4 * 4 && flags.allSatisfy { $0 == appearance.isHighContrast })
        #expect(plain.count == 5 * 4 && plain.allSatisfy { !$0 })
        let sides = Set(sidecar.cells.compactMap { cell in cell.views.first?.bubble.map { "\(cell.state.prefix { $0 != "-" }) \($0.side)" } })
        #expect(sides.isSuperset(of: ["stroked sent", "stroked received", "media sent", "media received", "card sent", "card received", "bare sent", "bare received"]))
        let stops = sidecar.cells.filter { $0.state.hasPrefix("sent-") }.compactMap { $0.views.first?.bubble?.fillStops }
        #expect(!stops.isEmpty && stops.allSatisfy { $0.count == 2 })
    }

    /// The state sheet's selection and waiting states and their opacity in `appearance`.
    static func checkBubbleStates(_ sidecar: GallerySidecar, in appearance: DesignAppearance) throws {
        let pending = appearance.isHighContrast ? 0.8 : 0.6
        let states = sidecar.cells.filter { $0.state.hasSuffix("-pending") || $0.state.hasSuffix("-settled") }
        #expect(states.count == 8)
        for cell in states {
            let view = try #require(cell.views.first, "\(cell.state)")
            let bubble = try #require(view.bubble, "\(cell.state)")
            #expect(cell.state.hasSuffix("-\(bubble.selection)-\(bubble.waiting)"), "\(cell.state)")
            #expect(abs(view.alpha - (bubble.waiting == "pending" ? pending : 1)) < 0.001, "\(cell.state)")
        }
    }

    /// Every swatch of the colour sheet names its role with the role's colour resolved in `appearance`.
    static func checkSwatches(_ sidecar: GallerySidecar, in appearance: DesignAppearance) throws {
        #expect(!sidecar.cells.isEmpty)
        for cell in sidecar.cells {
            let named = try #require(cell.views.first?.colours, "\(cell.state)")
            let role = try #require(ColourRole(rawValue: cell.state), "\(cell.state)")
            let hex = Self.hex(FabricColor.resolved(role, in: appearance))
            #expect(named.contains("fill \(cell.state) \(hex)"), "\(cell.state): \(named)")
        }
    }

    /// Drawn in memory a band at a time, a sheet's band is 2 pixels per point of its region whatever the display, its
    /// outer corner shows the window colour as the appearance draws it (light and dark differ), and every cell's
    /// component in the band draws something: more than one colour inside its frame. The two bands split at a row,
    /// so together they check every cell.
    @Test(arguments: GalleryRenderCase.all, GalleryBand.allCases)
    func everyGalleryCellDrawsOverItsAppearancesBackground(of render: GalleryRenderCase, band: GalleryBand) throws {
        // Arrange
        let window = FabricColor.color(.overlayOpaque)

        // Act
        let drawing = try GalleryRenderer.draw(render.sheet, appearance: render.appearance, band: band)
        let grid = try PixelGrid(drawing.bitmap)

        // Assert
        let region = drawing.region
        #expect(region.height > 0 && region.width == CGFloat(drawing.sidecar.size.width), "\(region)")
        #expect(grid.width == Int(region.width) * 2 && grid.height == Int(region.height) * 2, "\(region): \(grid.width) x \(grid.height) pixels")
        let light = FabricColor.components(of: window, in: .light), dark = FabricColor.components(of: window, in: .dark)
        #expect(light.deltaE(to: dark) > 10)
        let expected = render.appearance.isDark ? dark : light
        let corner = band == .upper ? grid[x: 2, y: 2] : grid[x: grid.width - 3, y: grid.height - 3]
        #expect(corner.deltaE(to: expected) < 1, "corner #\(String(corner.hex, radix: 16))")
        let cells = drawing.sidecar.cells.filter { region.contains(CGPoint(x: $0.frame.x, y: $0.frame.y)) }
        for cell in cells {
            let component = try #require(cell.views.first, "\(cell.state)")
            #expect(region.contains(CGRect(x: cell.frame.x, y: cell.frame.y, width: cell.frame.width, height: cell.frame.height)), "\(cell.state) crosses the band")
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
        let drawing = try GalleryRenderer.draw(.unreadMarks, appearance: .highContrastDark)

        // Act
        let render = try GalleryRenderer.write(drawing, into: folder)

        // Assert
        let size = drawing.sidecar.size
        let stem = "C3-unread-marks.dark.high.\(Int(size.width))x\(Int(size.height))"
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

    /// A columns form's explanation draws in the secondary label colour, not the row labels' colour, in dark and light
    /// (C18: "secondary text under the control"), and the gallery's grouped sample takes its own height, so its form
    /// never scrolls.
    @Test func formExplanationIsSecondaryAndTheGroupedSampleDoesNotScroll() throws {
        // Arrange
        let appearances: [DesignAppearance] = [.dark, .light]

        // Act
        let readings = try appearances.map { appearance -> LabelReading in
            let sheet = SolidSheet(frame: CGRect(x: 0, y: 0, width: 200, height: 60))
            let window = NSWindow(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = appearance.appearance
            window.contentView = sheet
            let host = NSHostingView(rootView: FormExplanation("\u{2588}\u{2588}\u{2588}\u{2588}\u{2588}"))
            host.frame = CGRect(origin: CGPoint(x: 10, y: 10), size: host.fittingSize)
            sheet.addSubview(host)
            window.layoutIfNeeded()
            sheet.layoutSubtreeIfNeeded()
            let grid = try PixelGrid(GalleryRenderer.bitmap(of: sheet))
            let scale = grid.width / 200
            let pixel = grid[x: Int(host.frame.midX) * scale, y: Int(host.frame.midY) * scale]
            window.close()
            let expected = FabricColor.resolved(.secondaryLabel, in: appearance).over(FabricColor.resolved(.overlayOpaque, in: appearance))
            return LabelReading(drawn: SRGBValue(red: pixel.red, green: pixel.green, blue: pixel.blue), expected: expected)
        }
        let grouped = try #require(
            ComponentGallery.cells(of: .forms, appearance: .dark, options: .standard).first { $0.state == "\(FormLayout.groupedSheet)" })
        let formSheet = SolidSheet(frame: CGRect(origin: .zero, size: CGSize(width: grouped.view.frame.width, height: grouped.view.frame.height)))
        let formWindow = NSWindow(contentRect: formSheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        formWindow.isReleasedWhenClosed = false
        formWindow.appearance = DesignAppearance.dark.appearance
        formWindow.contentView = formSheet
        formSheet.addSubview(grouped.view)
        formWindow.layoutIfNeeded()
        formSheet.layoutSubtreeIfNeeded()
        let scrollViews = Self.descendants(of: grouped.view).compactMap { $0 as? NSScrollView }
        let documents = scrollViews.map { ScrollFit(document: $0.documentView?.frame.height ?? 0, visible: $0.contentView.bounds.height) }
        formWindow.close()

        // Assert
        for (appearance, reading) in zip(appearances, readings) {
            #expect(
                reading.drawn.deltaE(to: reading.expected) < 3,
                "\(appearance): drew #\(String(reading.drawn.hex, radix: 16)), expected #\(String(reading.expected.hex, radix: 16))")
        }
        #expect(!documents.isEmpty)
        for fit in documents {
            #expect(fit.document > 0 && fit.document <= fit.visible + 0.5, "document \(fit.document) in \(fit.visible)")
        }
    }

    /// A columns form's section break is a separator across the pane, 20 pt in from each side [M 45a], not a divider in
    /// the control column: the sample Settings pane, `formWidth` (600) wide, draws one row of ink from 20 to 580 pt.
    @Test func columnsSectionBreakSpansThePane() throws {
        // Arrange
        let columns = try #require(
            ComponentGallery.cells(of: .forms, appearance: .dark, options: .standard).first { $0.state == "\(FormLayout.settingsColumns)" })
        let sheet = SolidSheet(frame: CGRect(origin: .zero, size: columns.view.frame.size))
        let window = NSWindow(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = DesignAppearance.dark.appearance
        window.contentView = sheet
        sheet.addSubview(columns.view)
        window.layoutIfNeeded()
        sheet.layoutSubtreeIfNeeded()
        sheet.displayIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: sheet))
        window.contentView = nil
        window.close()
        let scale = grid.width / max(1, Int(sheet.bounds.width))
        let background = grid.hex(x: 1, y: 1)
        let widest = (0..<grid.height).map { y in
            Self.longestRun(in: grid, y: y, differingFrom: background)
        }.max { $0.count < $1.count }

        // Assert
        #expect(sheet.bounds.width == FabricMetric[.formWidth])
        let line = try #require(widest)
        #expect(abs(CGFloat(line.lowerBound) / CGFloat(scale) - FormSectionBreak.inset) <= 1, "\(line)")
        #expect(abs(CGFloat(line.upperBound + 1) / CGFloat(scale) - (sheet.bounds.width - FormSectionBreak.inset)) <= 1, "\(line)")
    }

    /// The longest run of pixels in row `y` whose colour is not `background`.
    static func longestRun(in grid: PixelGrid, y: Int, differingFrom background: UInt32) -> ClosedRange<Int> {
        var best = 0...0, start: Int?
        for x in 0...grid.width {
            let differs = x < grid.width && grid.hex(x: x, y: y) != background
            switch (differs, start) {
            case (true, nil): start = x
            case (false, let first?):
                if x - first > best.count {
                    best = first...(x - 1)
                }
                start = nil
            default: break
            }
        }
        return best
    }

    /// Every view under `root`, `root` first.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    /// A render draws an AppKit label's translucent colour role once over its background, as the screen does: secondary
    /// and primary label text in dark and light read the role composited over the window background (within 2 ΔE),
    /// not the near-opaque colour of text drawn twice (DESIGN.md 5.4, M67).
    @Test func renderedLabelsDrawTheirRoleColourOnce() throws {
        // Arrange
        let cases = [
            LabelCase(appearance: .dark, role: .secondaryLabel), LabelCase(appearance: .dark, role: .label),
            LabelCase(appearance: .light, role: .secondaryLabel), LabelCase(appearance: .light, role: .label),
        ]

        // Act
        let readings = try cases.map { labelCase -> LabelReading in
            let appearance = labelCase.appearance, role = labelCase.role
            let sheet = SolidSheet(frame: CGRect(x: 0, y: 0, width: 200, height: 60))
            let window = NSWindow(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = appearance.appearance
            window.contentView = sheet
            let field = NSTextField(labelWithString: "\u{2588}\u{2588}\u{2588}\u{2588}")
            field.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize(for: .regular) * 2)
            field.textColor = FabricColor.color(role)
            field.frame = CGRect(x: 10, y: 10, width: 180, height: 40)
            sheet.addSubview(field)
            window.layoutIfNeeded()
            sheet.layoutSubtreeIfNeeded()
            let grid = try PixelGrid(GalleryRenderer.bitmap(of: sheet))
            let scale = grid.width / 200
            let pixel = grid[x: 40 * scale, y: 30 * scale]
            window.close()
            let expected = FabricColor.resolved(role, in: appearance).over(FabricColor.resolved(.overlayOpaque, in: appearance))
            return LabelReading(drawn: SRGBValue(red: pixel.red, green: pixel.green, blue: pixel.blue), expected: expected)
        }

        // Assert
        for (labelCase, reading) in zip(cases, readings) {
            #expect(
                reading.drawn.deltaE(to: reading.expected) < 2,
                "\(labelCase): drew #\(String(reading.drawn.hex, radix: 16)), expected #\(String(reading.expected.hex, radix: 16))")
        }
    }

    /// The text a render draws in place of AppKit's label fast path lands where the fast path puts it: with an opaque
    /// colour, whose double drawing does not show, the ink of a one-line, a centred, a truncated and a wrapped label at
    /// its fitting width, and of a one-line label at its intrinsic width, covers the same pixels within one pixel either
    /// way (DESIGN.md 5.4).
    @Test func offscreenLabelTextDrawsWhereTheFastPathDraws() throws {
        // Arrange
        let words = "Bring the extra rope for the second pitch, and the small cams too."
        let makers: [() -> NSTextField] = [
            { NSTextField(labelWithString: "No Conversation Selected") },
            {
                let field = NSTextField(labelWithString: "Messages you receive appear here.")
                field.alignment = .center
                return field
            },
            {
                let field = NSTextField(labelWithString: words)
                field.lineBreakMode = .byTruncatingTail
                return field
            },
            {
                let field = NSTextField(wrappingLabelWithString: words)
                field.preferredMaxLayoutWidth = 200
                return field
            },
        ]
        let widths: [LabelWidth] = [.fitting, .fitting, .fitting, .fitting, .intrinsic]

        // Act
        let pairs = try zip(makers + [makers[0]], widths).map { make, width -> [InkBox] in
            try [false, true].map { replaced in
                let sheet = SolidSheet(frame: CGRect(x: 0, y: 0, width: 260, height: 90))
                let window = NSWindow(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.appearance = DesignAppearance.dark.appearance
                window.contentView = sheet
                let field = make()
                field.font = FabricFont.font(.bubbleBody)
                field.textColor = SRGBValue(hex: 0xFFFFFF).color
                let size = width == .fitting ? field.fittingSize : field.intrinsicContentSize
                field.frame = CGRect(x: 10, y: 10, width: min(size.width, 200), height: size.height)
                sheet.addSubview(field)
                window.layoutIfNeeded()
                sheet.layoutSubtreeIfNeeded()
                if replaced {
                    #expect(OffscreenLabels.prepareForCaching(sheet) == 1)
                }
                let rep = try GalleryRenderer.blankBitmap(size: sheet.bounds.size)
                sheet.cacheDisplay(in: sheet.bounds, to: rep)
                window.close()
                return try Self.inkBox(in: PixelGrid(rep))
            }
        }

        // Assert
        for (index, pair) in pairs.enumerated() {
            let fastPath = pair[0], replaced = pair[1]
            #expect(fastPath.maxX > fastPath.minX && fastPath.maxY > fastPath.minY, "\(index): no ink")
            #expect(
                abs(fastPath.minX - replaced.minX) <= 1 && abs(fastPath.maxX - replaced.maxX) <= 1 && abs(fastPath.minY - replaced.minY) <= 1
                    && abs(fastPath.maxY - replaced.maxY) <= 1, "\(index): \(fastPath) vs \(replaced)")
        }
    }

    /// `RRGGBBAA` of a value, as the sidecar writes it.
    static func hex(_ value: SRGBValue) -> String {
        let rgb = String(value.hex, radix: 16, uppercase: true)
        let alpha = String(Int((max(0, min(1, value.alpha)) * 255).rounded()), radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 6 - rgb.count)) + rgb + String(repeating: "0", count: max(0, 2 - alpha.count)) + alpha
    }

    /// The pixel box of every pixel brighter than the dark window background by more than a quarter.
    static func inkBox(in grid: PixelGrid) -> InkBox {
        var box = InkBox(minX: Int.max, minY: Int.max, maxX: Int.min, maxY: Int.min)
        for y in 0..<grid.height {
            for x in 0..<grid.width {
                guard grid.red(x: x, y: y) > 0.4 else {
                    continue
                }
                box = InkBox(minX: min(box.minX, x), minY: min(box.minY, y), maxX: max(box.maxX, x), maxY: max(box.maxY, y))
            }
        }
        return box
    }

    /// A sheet's upper and lower bands, drawn apart, are its whole drawing cut at a row: stacked, they hold exactly
    /// the whole sheet's pixels, so the band render cases check the pixels a render writes.
    @Test func galleryBandsStackIntoTheWholeSheet() throws {
        // Arrange
        let whole = try PixelGrid(GalleryRenderer.draw(.unreadMarks, appearance: .highContrastDark).bitmap)

        // Act
        let upper = try GalleryRenderer.draw(.unreadMarks, appearance: .highContrastDark, band: .upper)
        let lower = try GalleryRenderer.draw(.unreadMarks, appearance: .highContrastDark, band: .lower)

        // Assert
        #expect(upper.region.maxY == lower.region.minY && upper.region.minY == 0 && lower.region.maxY == CGFloat(upper.sidecar.size.height))
        #expect(upper.region.height > 0 && lower.region.height > 0)
        #expect(try PixelGrid(upper.bitmap).stacked(over: PixelGrid(lower.bitmap)) == whole)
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
        var colours: Set<UInt32> = []
        let factor = Double(scale)
        let minX = max(0, Int(frame.x * factor)), maxX = min(grid.width, Int((frame.x + frame.width) * factor))
        let minY = max(0, Int(frame.y * factor)), maxY = min(grid.height, Int((frame.y + frame.height) * factor))
        for y in stride(from: minY, to: maxY, by: 2) {
            for x in stride(from: minX, to: maxX, by: 2) {
                colours.insert(grid.hex(x: x, y: y))
                if colours.count > 2 {
                    return colours.count
                }
            }
        }
        return colours.count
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

/// An opaque sheet in the window background colour, for render probes.
private final class SolidSheet: NSView {
    /// Lays out top to bottom, as the gallery's sheets do.
    override var isFlipped: Bool {
        true
    }

    /// Fills the window background.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.overlayOpaque).setFill()
        dirtyRect.fill()
    }
}

/// A label probe's appearance and colour role.
private struct LabelCase {
    /// The appearance rendered.
    let appearance: DesignAppearance
    /// The label's colour role.
    let role: ColourRole
}

/// What a label probe drew and what the screen would show.
private struct LabelReading {
    /// The rendered pixel.
    let drawn: SRGBValue
    /// The role composited once over the background.
    let expected: SRGBValue
}

/// The pixel bounds of a render's ink.
struct InkBox: CustomStringConvertible {
    /// The leftmost inked column.
    let minX: Int
    /// The topmost inked row.
    let minY: Int
    /// The rightmost inked column.
    let maxX: Int
    /// The lowest inked row.
    let maxY: Int

    /// The box for test messages.
    var description: String {
        "x \(minX)...\(maxX) y \(minY)...\(maxY)"
    }
}

/// The width a label probe gives its field.
enum LabelWidth {
    /// `fittingSize`, as Auto Layout and `sizeToFit` give it.
    case fitting
    /// `intrinsicContentSize`, as the gallery's hand layouts give it.
    case intrinsic
}

/// A scroll view's document height against the height it shows.
private struct ScrollFit {
    /// The document's height.
    let document: CGFloat
    /// The visible height.
    let visible: CGFloat
}

/// One sheet in one appearance, as a parameterized render test's argument.
struct GalleryRenderCase: Sendable, CustomTestStringConvertible {
    /// Every sheet in every appearance.
    static let all = GallerySheet.allCases.flatMap { sheet in DesignAppearance.allCases.map { GalleryRenderCase(sheet: sheet, appearance: $0) } }

    /// The sheet.
    let sheet: GallerySheet
    /// The appearance.
    let appearance: DesignAppearance

    /// The case as test reports name it.
    var testDescription: String {
        "\(sheet.rawValue) \(appearance.rawValue)"
    }
}
