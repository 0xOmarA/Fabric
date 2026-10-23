import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The component gallery (W14.1, DESIGN.md 5.3 set A): every component of W14.1 in every state, rendered offscreen in
/// four appearances with sidecars.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct ComponentGalleryTests {
    /// Every sheet renders in light, dark, high-contrast light and high-contrast dark: a 2x sRGB PNG and a sidecar whose
    /// cells are exactly the states the component's enumerations define, each cell drawing something (more than one
    /// colour inside the component's frame), the appearances differing, every two-sided bubble variant drawn on both
    /// sides, Increase Contrast adding the edge to received bubbles, received photos and cards and to nothing of one's
    /// own, own bubbles carrying their gradient stops, the state sheet's bubbles recording their selection and waiting
    /// state with a waiting bubble faded as a whole, every colour swatch naming the role it paints with its resolved
    /// colour (5.4 step 6), and no window ever shown.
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
            let edged = ["received-", "card-", "media-received-"], never = ["sent-", "plain-", "media-sent-", "bare-"]
            let flags = render.sidecar.cells.filter { cell in edged.contains { cell.state.hasPrefix($0) } }.compactMap { $0.views.first?.bubble?.edge }
            let plain = render.sidecar.cells.filter { cell in never.contains { cell.state.hasPrefix($0) } }.compactMap { $0.views.first?.bubble?.edge }
            #expect(flags.count == 4 * 4 && flags.allSatisfy { $0 == render.appearance.isHighContrast }, "\(render.appearance)")
            #expect(plain.count == 5 * 4 && plain.allSatisfy { !$0 }, "\(render.appearance)")
            let sides = Set(render.sidecar.cells.compactMap { cell in cell.views.first?.bubble.map { "\(cell.state.prefix { $0 != "-" }) \($0.side)" } })
            #expect(sides.isSuperset(of: ["stroked sent", "stroked received", "media sent", "media received", "card sent", "card received", "bare sent", "bare received"]))
            let stops = render.sidecar.cells.filter { $0.state.hasPrefix("sent-") }.compactMap { $0.views.first?.bubble?.fillStops }
            #expect(!stops.isEmpty && stops.allSatisfy { $0.count == 2 }, "\(render.appearance)")
        }
        for render in renders where render.sheet == .bubbleStates {
            let pending = render.appearance.isHighContrast ? 0.8 : 0.6
            let states = render.sidecar.cells.filter { $0.state.hasSuffix("-pending") || $0.state.hasSuffix("-settled") }
            #expect(states.count == 8, "\(render.appearance)")
            for cell in states {
                let view = try #require(cell.views.first, "\(cell.state)")
                let bubble = try #require(view.bubble, "\(cell.state)")
                #expect(cell.state.hasSuffix("-\(bubble.selection)-\(bubble.waiting)"), "\(cell.state)")
                #expect(abs(view.alpha - (bubble.waiting == "pending" ? pending : 1)) < 0.001, "\(cell.state) \(render.appearance)")
            }
        }
        for render in renders where render.sheet == .colours {
            for cell in render.sidecar.cells {
                let colours = try #require(cell.views.first?.colours, "\(cell.state)")
                let role = try #require(ColourRole(rawValue: cell.state), "\(cell.state)")
                let hex = Self.hex(FabricColor.resolved(role, in: render.appearance))
                #expect(colours.contains("fill \(cell.state) \(hex)"), "\(cell.state) \(render.appearance): \(colours)")
            }
        }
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
            let bitmap = try GalleryRenderer.bitmap(of: sheet)
            let scale = bitmap.pixelsWide / 200
            let pixel = try #require(bitmap.colorAt(x: Int(host.frame.midX) * scale, y: Int(host.frame.midY) * scale))
            window.close()
            let expected = FabricColor.resolved(.secondaryLabel, in: appearance).over(FabricColor.resolved(.overlayOpaque, in: appearance))
            return LabelReading(drawn: SRGBValue(red: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent), expected: expected)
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
        let bitmap = try GalleryRenderer.bitmap(of: sheet)
        window.contentView = nil
        window.close()
        let scale = bitmap.pixelsWide / max(1, Int(sheet.bounds.width))
        let background = Self.colour(in: bitmap, x: 1, y: 1)
        let widest = (0..<bitmap.pixelsHigh).map { y in
            Self.longestRun(in: bitmap, y: y, differingFrom: background)
        }.max { $0.count < $1.count }

        // Assert
        #expect(sheet.bounds.width == FabricMetric[.formWidth])
        let line = try #require(widest)
        #expect(abs(CGFloat(line.lowerBound) / CGFloat(scale) - FormSectionBreak.inset) <= 1, "\(line)")
        #expect(abs(CGFloat(line.upperBound + 1) / CGFloat(scale) - (sheet.bounds.width - FormSectionBreak.inset)) <= 1, "\(line)")
    }

    /// The longest run of pixels in row `y` whose colour is not `background`.
    static func longestRun(in bitmap: NSBitmapImageRep, y: Int, differingFrom background: UInt32) -> ClosedRange<Int> {
        var best = 0...0, start: Int?
        for x in 0...bitmap.pixelsWide {
            let differs = x < bitmap.pixelsWide && colour(in: bitmap, x: x, y: y) != background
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
            let bitmap = try GalleryRenderer.bitmap(of: sheet)
            let scale = bitmap.pixelsWide / 200
            let pixel = try #require(bitmap.colorAt(x: 40 * scale, y: 30 * scale))
            window.close()
            let expected = FabricColor.resolved(role, in: appearance).over(FabricColor.resolved(.overlayOpaque, in: appearance))
            return LabelReading(drawn: SRGBValue(red: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent), expected: expected)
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
                guard let rep = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) else {
                    throw GalleryRenderError.bitmap
                }
                sheet.cacheDisplay(in: sheet.bounds, to: rep)
                window.close()
                return Self.inkBox(in: rep)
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
    static func inkBox(in bitmap: NSBitmapImageRep) -> InkBox {
        var box = InkBox(minX: Int.max, minY: Int.max, maxX: Int.min, maxY: Int.min)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let colour = bitmap.colorAt(x: x, y: y), colour.redComponent > 0.4 else {
                    continue
                }
                box = InkBox(minX: min(box.minX, x), minY: min(box.minY, y), maxX: max(box.maxX, x), maxY: max(box.maxY, y))
            }
        }
        return box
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
