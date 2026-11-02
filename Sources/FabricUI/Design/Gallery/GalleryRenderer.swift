package import AppKit
internal import CoreImage
package import Foundation

/// Renders the component gallery offscreen (DESIGN.md 5.4): each sheet in a window that is never ordered onto the
/// screen, drawn with `cacheDisplay(in:to:)` into a bitmap made at an explicit pixel size (scale 2) in sRGB, and
/// written as a PNG with a sidecar JSON beside it. Nothing reads the screen, the display's backing scale or its colour
/// space, and nothing asks for a permission.
///
/// A render has three steps, so tests take only the ones they check: `sidecar(of:appearance:)` lays a sheet out and
/// describes it without drawing; `draw(_:appearance:)` also draws it into memory; `write(_:into:)` encodes a drawing
/// and writes its files. Files are named as the render matrix names them:
/// `<folder>/gallery/<sheet>.<appearance>.<contrast>.<width>x<height>.png` and `.json`.
///
/// ```swift
/// let renders = try GalleryRenderer.renderAll(into: folder)
/// ```
@MainActor
package enum GalleryRenderer {
    /// The width of every sheet in points.
    package static let sheetWidth: CGFloat = 960
    /// The width of one cell.
    package static let cellWidth: CGFloat = 310
    /// The padding around and between cells.
    package static let padding: CGFloat = 12
    /// The height of a cell's caption.
    package static let captionHeight: CGFloat = 16
    /// Pixels per point of every render (DESIGN.md 5.4): fixed, so a render is the same on every display.
    package static let scale = 2

    /// Renders every sheet in every appearance into `folder`, returning what was written.
    package static func renderAll(into folder: URL) throws(GalleryRenderError) -> [GalleryRender] {
        var renders: [GalleryRender] = []
        for sheet in GallerySheet.allCases {
            for appearance in DesignAppearance.allCases {
                renders.append(try render(sheet, appearance: appearance, into: folder))
            }
        }
        return renders
    }

    /// The display options a render in `appearance` uses: Increase Contrast with the high-contrast appearances (set C
    /// of DESIGN.md 5.3), the system defaults otherwise.
    package static func options(for appearance: DesignAppearance) -> DisplayOptions {
        DisplayOptions(contrast: appearance.isHighContrast ? .increased : .standard)
    }

    /// Renders `sheet` in `appearance` into `folder`: drawn, then written.
    package static func render(_ sheet: GallerySheet, appearance: DesignAppearance, into folder: URL) throws(GalleryRenderError) -> GalleryRender {
        try write(draw(sheet, appearance: appearance), into: folder)
    }

    /// The sidecar of `sheet` laid out in `appearance`, with nothing drawn: the cells, their frames and every view's
    /// recorded state, as a render would write them.
    package static func sidecar(of sheet: GallerySheet, appearance: DesignAppearance) throws(GalleryRenderError) -> GallerySidecar {
        try withSheet(sheet, appearance: appearance) { placed throws(GalleryRenderError) in placed.sidecar }
    }

    /// The sidecar of `sheet` built, laid out and displayed in `appearance` as production views are, without the
    /// preparations for caching a render makes (`OffscreenGlass` sets label colours of its own), so it records exactly
    /// what the views hold.
    package static func productionSidecar(of sheet: GallerySheet, appearance: DesignAppearance) throws(GalleryRenderError) -> GallerySidecar {
        try withSheet(sheet, appearance: appearance, steps: .production) { placed throws(GalleryRenderError) in placed.sidecar }
    }

    /// The sidecar of `sheet` built, laid out and displayed in `change.from` in a window that stays open, then switched
    /// to `change.to` in that same window and laid out and displayed again (DESIGN.md 2.7.2 and 3.0's
    /// `rolesResolveAtDrawTime`: no colour is cached across an appearance change). Nothing is prepared for caching, as
    /// in `productionSidecar(of:appearance:)`, and the cells are built with the display options of `change.from`, which
    /// `change.to` shares.
    package static func sidecar(of sheet: GallerySheet, after change: AppearanceChange) throws(GalleryRenderError) -> GallerySidecar {
        try withSheet(sheet, appearance: change.from, steps: .switching(to: change.to)) { placed throws(GalleryRenderError) in placed.sidecar }
    }

    /// `sheet` laid out and drawn in `appearance`, in memory: its sidecar and its bitmap, nothing encoded or written.
    package static func draw(_ sheet: GallerySheet, appearance: DesignAppearance) throws(GalleryRenderError) -> GalleryDrawing {
        try withSheet(sheet, appearance: appearance) { placed throws(GalleryRenderError) in
            GalleryDrawing(sheet: sheet, appearance: appearance, sidecar: placed.sidecar, bitmap: try bitmap(of: placed.view), bezels: placed.bezels)
        }
    }

    /// `sheet` laid out in `appearance` with only `band` of it drawn, in memory: a test that checks every cell's pixels
    /// draws a sheet a band at a time, so no one step draws more than `GalleryBand.maximumHeight` points of it. Throws
    /// `noSuchBand` when the sheet has fewer bands.
    ///
    /// `cacheDisplay(in:to:)` runs the drawing of every visible view of the sheet, clipped to the rectangle, so before
    /// drawing, the sheet's backgrounds, captions and components that lie wholly outside the band are hidden (after
    /// the sidecar is taken): the step then draws the band's cells only. Nothing of a cell draws outside it, and a row
    /// ends a padding above the next, so the band's pixels are the whole drawing's.
    package static func draw(_ sheet: GallerySheet, appearance: DesignAppearance, band: GalleryBand) throws(GalleryRenderError) -> GalleryBandDrawing {
        try withSheet(sheet, appearance: appearance) { placed throws(GalleryRenderError) in
            guard let region = band.region(in: placed.sidecar) else {
                throw .noSuchBand(band.index)
            }
            return try bandDrawing(of: placed, sheet: sheet, appearance: appearance, band: band, region: region)
        }
    }

    /// `band` of `sheet` laid out once in `appearance` and drawn twice: first with every view of the sheet visible,
    /// clipped to the band (the rows of the whole sheet's drawing), then with the views outside the band hidden, as
    /// `draw(_:appearance:band:)` draws it. A test compares the two to show that hiding the rest of the sheet changes
    /// none of the band's pixels, without paying for a drawing of the whole sheet. Throws `noSuchBand` when the sheet
    /// has fewer bands.
    package static func drawBandBothWays(_ sheet: GallerySheet, appearance: DesignAppearance, band: GalleryBand) throws(GalleryRenderError) -> GalleryBandComparison {
        try withSheet(sheet, appearance: appearance) { placed throws(GalleryRenderError) in
            guard let region = band.region(in: placed.sidecar) else {
                throw .noSuchBand(band.index)
            }
            let everyView = try bitmap(of: placed.view, in: region)
            let drawing = try bandDrawing(of: placed, sheet: sheet, appearance: appearance, band: band, region: region)
            return GalleryBandComparison(band: drawing, everyView: everyView)
        }
    }

    /// `region` (`band`'s rectangle) of the placed sheet drawn with the sheet's backgrounds, captions and components
    /// that lie wholly outside it hidden, the one band drawing both `draw(_:appearance:band:)` and
    /// `drawBandBothWays(_:appearance:band:)` make.
    private static func bandDrawing(
        of placed: PlacedSheet, sheet: GallerySheet, appearance: DesignAppearance, band: GalleryBand, region: CGRect
    ) throws(GalleryRenderError) -> GalleryBandDrawing {
        for view in placed.view.subviews where !view.frame.intersects(region) {
            view.isHidden = true
        }
        return GalleryBandDrawing(sheet: sheet, appearance: appearance, sidecar: placed.sidecar, band: band, region: region, bitmap: try bitmap(of: placed.view, in: region))
    }

    /// Encodes `drawing`'s critic pass (its plain pass with the tinted push buttons painted, `OffscreenTints`) as a PNG
    /// and writes it with its sidecar under `folder/gallery/`.
    package static func write(_ drawing: GalleryDrawing, into folder: URL) throws(GalleryRenderError) -> GalleryRender {
        let critic = try OffscreenTints.criticPass(of: drawing.bitmap, painting: drawing.bezels)
        guard let data = critic.representation(using: .png, properties: [:]) else {
            throw .bitmap
        }
        let directory = folder.appending(path: "gallery", directoryHint: .isDirectory)
        let png = directory.appending(path: drawing.fileName + ".png")
        let sidecarURL = directory.appending(path: drawing.fileName + ".json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: png)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(drawing.sidecar).write(to: sidecarURL)
        } catch {
            throw .write(png.path(percentEncoded: false), String(describing: error))
        }
        return GalleryRender(sheet: drawing.sheet, appearance: drawing.appearance, png: png, sidecarURL: sidecarURL, sidecar: drawing.sidecar, bitmap: critic)
    }

    /// Lays `sheet` out in `appearance` in a borderless window that is never ordered in, made ready for caching
    /// (`OffscreenLabels`, `OffscreenGlass`) so its sidecar records what a render draws, and hands it to `body`; the
    /// window is closed afterwards whatever `body` did. It all runs in its own autorelease pool: a sheet's window,
    /// views and drawing buffers (tens of megabytes at scale 2) go when the step ends, not when the caller's run loop
    /// next drains, so a run of renders on the main actor does not pile them up. The accent is pinned to Fabric's
    /// Multicolor asset values throughout (`FabricColor.accentSource`), so the Mac's accent never leaks in (5.4 step 4).
    private static func withSheet<Value>(
        _ sheet: GallerySheet, appearance: DesignAppearance, steps: SheetSteps = .render, _ body: (PlacedSheet) throws(GalleryRenderError) -> Value
    ) throws(GalleryRenderError) -> Value {
        try FabricColor.$accentSource.withValue(.multicolor) {
            autoreleasepool { () -> Result<Value, GalleryRenderError> in
                do throws(GalleryRenderError) {
                    return .success(try placed(sheet, appearance: appearance, steps: steps, body))
                } catch {
                    return .failure(error)
                }
            }
        }.get()
    }

    /// The body of `withSheet(_:appearance:_:)`, inside its autorelease pool.
    private static func placed<Value>(
        _ sheet: GallerySheet, appearance: DesignAppearance, steps: SheetSteps, _ body: (PlacedSheet) throws(GalleryRenderError) -> Value
    ) throws(GalleryRenderError) -> Value {
        let options = options(for: appearance)
        let cells = ComponentGallery.cells(of: sheet, appearance: appearance, options: options)
        let layout = SheetLayout(cells: cells, width: sheetWidth, cellWidth: cellWidth, padding: padding, captionHeight: captionHeight)
        let sheetView = GallerySheetView(frame: CGRect(origin: .zero, size: layout.size))
        sheetView.contrast = options.contrast
        let window = NSWindow(contentRect: sheetView.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = sheetView
        defer {
            window.contentView = nil
            window.close()
        }
        for (cell, frame) in zip(cells, layout.cellFrames) {
            sheetView.add(cell, in: frame)
        }
        window.layoutIfNeeded()
        sheetView.layoutSubtreeIfNeeded()
        for cell in cells {
            cell.view.layoutSubtreeIfNeeded()
        }
        if case .render = steps {
            OffscreenLabels.prepareForCaching(sheetView)
            OffscreenGlass.prepareForCaching(sheetView)
        }
        sheetView.displayIfNeeded()
        var shown = appearance
        if case .switching(let next) = steps {
            window.appearance = next.appearance
            window.layoutIfNeeded()
            sheetView.layoutSubtreeIfNeeded()
            for cell in cells {
                cell.view.layoutSubtreeIfNeeded()
            }
            sheetView.displayIfNeeded()
            shown = next
        }
        guard !window.isVisible else {
            throw .windowShown
        }
        let sidecar = GallerySidecar(
            sheet: sheet.rawValue, appearance: shown.rawValue, options: GallerySidecar.Options(options), scale: scale,
            size: GallerySidecar.Size(layout.size), cells: zip(cells, layout.cellFrames).map { cell, frame in
                GallerySidecar.Cell(state: cell.state, frame: GallerySidecar.Frame(frame), views: GallerySidecar.views(in: cell.view, root: sheetView, appearance: shown))
            })
        return try body(PlacedSheet(view: sheetView, sidecar: sidecar, bezels: OffscreenTints.bezels(in: sheetView)))
    }

    /// `view` drawn into a new bitmap of `scale` pixels per point in sRGB, starting transparent, with AppKit's labels
    /// made ready first so their text draws once (`OffscreenLabels`) and label roles on glass drawn at full opacity
    /// (`OffscreenGlass`), as DESIGN.md 5.4 makes every render. The bitmap's size and colour space never depend on the
    /// display, and AppKit converts every colour into sRGB as it draws, so no whole-image conversion follows.
    package static func bitmap(of view: NSView) throws(GalleryRenderError) -> NSBitmapImageRep {
        try bitmap(of: view, in: view.bounds)
    }

    /// `rect` of `view` (in its coordinates) drawn as `bitmap(of:)` draws a whole view.
    private static func bitmap(of view: NSView, in rect: CGRect) throws(GalleryRenderError) -> NSBitmapImageRep {
        let rep = try blankBitmap(size: rect.size)
        OffscreenLabels.prepareForCaching(view)
        OffscreenGlass.prepareForCaching(view)
        view.cacheDisplay(in: rect, to: rep)
        return rep
    }

    /// A transparent bitmap `size` points large at `scale` pixels per point, for `cacheDisplay(in:to:)`: its pixel size
    /// is the caller's, never the display's backing scale.
    package static func blankBitmap(size: CGSize) throws(GalleryRenderError) -> NSBitmapImageRep {
        let rep = try blankBitmap(pixelsWide: Int((size.width * CGFloat(scale)).rounded(.up)), pixelsHigh: Int((size.height * CGFloat(scale)).rounded(.up)))
        rep.size = size
        return rep
    }

    /// The Core Image context blank bitmaps come from: one per process, on the CPU (a clear image needs no GPU, and
    /// none is set up for it), without colour management.
    private nonisolated static let blankContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .useSoftwareRenderer: true])

    /// A transparent bitmap of exactly `pixelsWide` by `pixelsHigh` pixels, 8-bit RGBA with premultiplied alpha last,
    /// tagged sRGB, so whatever draws into it is converted into sRGB as it draws. Its pixels come from Core Image
    /// without colour management (a clear image needs none), which is the one way to make an empty bitmap of a chosen
    /// layout without raw pointers.
    nonisolated package static func blankBitmap(pixelsWide: Int, pixelsHigh: Int) throws(GalleryRenderError) -> NSBitmapImageRep {
        guard pixelsWide > 0, pixelsHigh > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw .bitmap
        }
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        guard let pixels = blankContext.createCGImage(clear, from: clear.extent, format: .RGBA8, colorSpace: srgb) else {
            throw .bitmap
        }
        return NSBitmapImageRep(cgImage: pixels)
    }
}

/// What happens to a sheet in its offscreen window before its sidecar is taken.
private enum SheetSteps {
    /// Made ready for caching (`OffscreenLabels`, `OffscreenGlass`), as every render is.
    case render
    /// Laid out and displayed as production views are, nothing prepared.
    case production
    /// Laid out and displayed as production views are, then switched to another appearance in the same window and
    /// displayed again.
    case switching(to: DesignAppearance)
}

/// An appearance change with the window open between two appearances of one contrast, so the display options the
/// sheet's views hold stay right (DESIGN.md 3.0 `rolesResolveAtDrawTime`).
nonisolated package enum AppearanceChange: Sendable, Hashable, CaseIterable, CustomStringConvertible {
    /// Light to dark.
    case lightToDark
    /// Dark to light.
    case darkToLight
    /// Light to dark, both with Increase Contrast.
    case highContrastLightToDark
    /// Dark to light, both with Increase Contrast.
    case highContrastDarkToLight

    /// The appearance the window opens in.
    package var from: DesignAppearance {
        switch self {
        case .lightToDark: .light
        case .darkToLight: .dark
        case .highContrastLightToDark: .highContrastLight
        case .highContrastDarkToLight: .highContrastDark
        }
    }

    /// The appearance it switches to.
    package var to: DesignAppearance {
        switch self {
        case .lightToDark: .dark
        case .darkToLight: .light
        case .highContrastLightToDark: .highContrastDark
        case .highContrastDarkToLight: .highContrastLight
        }
    }

    /// "light to dark", for test names.
    package var description: String {
        "\(from.rawValue) to \(to.rawValue)"
    }
}

/// A sheet laid out in its offscreen window, for the duration of one render step.
@MainActor
private struct PlacedSheet {
    /// The sheet's view, in its window.
    let view: NSView
    /// What the sheet holds, as a render records it.
    let sidecar: GallerySidecar
    /// The tinted push buttons the critic pass paints.
    let bezels: [TintedBezel]
}

/// One sheet drawn in memory: what `GalleryRenderer.write(_:into:)` encodes, and what render tests read without
/// touching the disk.
@MainActor
package struct GalleryDrawing {
    /// The sheet.
    package let sheet: GallerySheet
    /// The appearance.
    package let appearance: DesignAppearance
    /// The sheet's sidecar.
    package let sidecar: GallerySidecar
    /// The plain pass: what AppKit drew, in sRGB, `GalleryRenderer.scale` pixels per point.
    package let bitmap: NSBitmapImageRep
    /// The tinted push buttons the critic pass paints over the plain pass when the drawing is written.
    package let bezels: [TintedBezel]

    /// The file name both files share, without extension: `<sheet>.<light|dark>.<standard|high>.<width>x<height>`.
    package var fileName: String {
        "\(sheet.rawValue).\(appearance.isDark ? "dark" : "light").\(appearance.isHighContrast ? "high" : "standard")"
            + ".\(Int(sidecar.size.width))x\(Int(sidecar.size.height))"
    }
}

/// One of the parts a sheet is drawn in by `GalleryRenderer.draw(_:appearance:band:)`: whole rows of cells, top to
/// bottom, each band as many rows as fit in `maximumHeight`, so every cell lies wholly in one band and no band's
/// drawing is more than 1,200 pixel rows of the sheet (a single row taller than that is a band of its own).
nonisolated package struct GalleryBand: Sendable, Hashable, CustomStringConvertible {
    /// The tallest a band of more than one row is, in points: at scale 2 a band of the 960 pt sheet is then at most
    /// 1920 x 1200 pixels, which one test case draws well inside its time.
    package static let maximumHeight: Double = 600

    /// The band's place, 0 at the sheet's top.
    package let index: Int

    /// The band at `index` from the sheet's top; nothing for a negative index.
    package init?(index: Int) {
        guard index >= 0 else {
            return nil
        }
        self.index = index
    }

    /// The band for test reports.
    package var description: String {
        "band \(index)"
    }

    /// This band's rectangle in the sheet `sidecar` describes, in whole points with y down; nothing when the sheet has
    /// fewer bands.
    package func region(in sidecar: GallerySidecar) -> CGRect? {
        let regions = Self.regions(in: sidecar)
        return regions.indices.contains(index) ? regions[index] : nil
    }

    /// Every band of the sheet `sidecar` describes, top first: the sheet cut at row tops (rounded down to whole points;
    /// rows are a padding apart, so no cell of the row above reaches its cut), each cut the lowest row top within
    /// `maximumHeight` of the band's top, or the next row top when even that is further; the last band ends at the
    /// sheet's bottom. Together they cover the sheet without overlapping.
    package static func regions(in sidecar: GallerySidecar) -> [CGRect] {
        let height = sidecar.size.height
        let tops = Set(sidecar.cells.map { $0.frame.y.rounded(.down) }).sorted()
        var cuts: [Double] = [0]
        var top = 0.0
        while height - top > maximumHeight {
            let below = tops.filter { $0 > top && $0 < height }
            guard let next = below.last(where: { $0 - top <= maximumHeight }) ?? below.first else {
                break
            }
            cuts.append(next)
            top = next
        }
        cuts.append(height)
        return zip(cuts, cuts.dropFirst()).map { upper, lower in CGRect(x: 0, y: upper, width: sidecar.size.width, height: lower - upper) }
    }
}

/// One band of a sheet drawn in memory, with the whole sheet's sidecar; never written to disk.
@MainActor
package struct GalleryBandDrawing {
    /// The sheet.
    package let sheet: GallerySheet
    /// The appearance.
    package let appearance: DesignAppearance
    /// The whole sheet's sidecar.
    package let sidecar: GallerySidecar
    /// The band drawn.
    package let band: GalleryBand
    /// The band's rectangle in the sheet, in points with y down; the bitmap's top left pixel is its origin.
    package let region: CGRect
    /// The band drawn in sRGB, `GalleryRenderer.scale` pixels per point.
    package let bitmap: NSBitmapImageRep
}

/// One band drawn both ways by `GalleryRenderer.drawBandBothWays(_:appearance:band:)`.
@MainActor
package struct GalleryBandComparison {
    /// The band drawn with the sheet's views outside it hidden, as `GalleryRenderer.draw(_:appearance:band:)` draws it.
    package let band: GalleryBandDrawing
    /// The same rectangle drawn first, with every view of the sheet visible: the band's rows of the whole drawing.
    package let everyView: NSBitmapImageRep
}

/// One rendered sheet.
@MainActor
package struct GalleryRender {
    /// The sheet.
    package let sheet: GallerySheet
    /// The appearance.
    package let appearance: DesignAppearance
    /// The PNG's location.
    package let png: URL
    /// The sidecar's location.
    package let sidecarURL: URL
    /// The sidecar's content.
    package let sidecar: GallerySidecar
    /// The written sRGB bitmap: the critic pass.
    package let bitmap: NSBitmapImageRep
}

/// Why a gallery render failed.
nonisolated package enum GalleryRenderError: Error, Sendable, Equatable {
    /// A render window became visible, which must never happen.
    case windowShown
    /// The bitmap could not be made or encoded.
    case bitmap
    /// A file could not be written.
    case write(String, String)
    /// The band with this index is below the sheet's last band.
    case noSuchBand(Int)
}

/// Where each cell of a sheet goes: cells flow left to right in columns of `cellWidth`, a wide cell takes a row.
@MainActor
private struct SheetLayout {
    /// Each cell's frame in the sheet (flipped: y down), caption included.
    let cellFrames: [CGRect]
    /// The sheet's size, in whole points.
    let size: CGSize

    /// Lays out `cells` in a sheet `width` wide.
    init(cells: [GalleryCell], width: CGFloat, cellWidth: CGFloat, padding: CGFloat, captionHeight: CGFloat) {
        var frames: [CGRect] = []
        var x = padding, y = padding, rowHeight: CGFloat = 0
        for cell in cells {
            let content = cell.view.frame.size
            let cellSize = CGSize(width: max(cellWidth, content.width + 2 * padding), height: content.height + captionHeight + 2 * padding)
            if x + cellSize.width > width - padding, x > padding {
                x = padding
                y += rowHeight + padding
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: cellSize))
            x += cellSize.width + padding
            rowHeight = max(rowHeight, cellSize.height)
        }
        cellFrames = frames
        // Whole points: a window gives its content view a whole-point height, so a fractional one would make the drawn
        // sheet taller than its sidecar and its file name says.
        size = CGSize(width: width, height: (y + rowHeight + padding).rounded(.up))
    }
}

/// The sheet: the window background with every cell's background, caption and component.
private final class GallerySheetView: NSView {
    /// The contrast the sheet is drawn with, for the cells' surfaces.
    var contrast: ContrastSetting = .standard

    /// Sheets lay out top to bottom.
    override var isFlipped: Bool {
        true
    }

    /// Adds `cell` in `frame`: its background, its caption above, its component centred below.
    func add(_ cell: GalleryCell, in frame: CGRect) {
        let background = GalleryCellBackground(frame: frame, background: cell.background, contrast: contrast)
        addSubview(background)
        let caption = NSTextField(labelWithString: cell.state)
        caption.font = FabricFont.font(.popoverDetail)
        let surface = cell.background.colour(in: DesignAppearance(effectiveAppearance, contrast: contrast))
        caption.textColor = surface.relativeLuminance < 0.18 ? FabricColor.resolved(.listMeta, in: .dark).color : FabricColor.color(.metaText)
        caption.frame = CGRect(x: frame.minX + 8, y: frame.minY + 4, width: frame.width - 16, height: GalleryRenderer.captionHeight)
        addSubview(caption)
        let content = cell.view.frame.size
        cell.view.frame = CGRect(
            x: frame.midX - content.width / 2, y: frame.minY + GalleryRenderer.captionHeight + GalleryRenderer.padding, width: content.width,
            height: content.height)
        addSubview(cell.view)
    }

    /// Fills the window background.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        dirtyRect.fill()
    }
}

/// A cell's background.
private final class GalleryCellBackground: NSView {
    /// What it stands for.
    let background: GalleryBackground
    /// The contrast the sheet is drawn with.
    let contrast: ContrastSetting

    /// A background of `background`.
    init(frame: CGRect, background: GalleryBackground, contrast: ContrastSetting) {
        self.background = background
        self.contrast = contrast
        super.init(frame: frame)
    }

    /// Backgrounds are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Fills the cell, and on a selected-pill cell draws the pill's 1 pt `listSelectedEdge` inside it where the
    /// appearance has one (Increase Contrast, 2.6.5 and 2.9.9), so the stand-in is the pill its marks belong to.
    override func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        background.colour(in: appearance).color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
        guard let edge = background.edge(in: appearance) else {
            return
        }
        edge.color.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius - 0.5, yRadius: Self.radius - 0.5)
        path.lineWidth = 1
        path.stroke()
    }

    /// The cell's corner radius.
    static let radius: CGFloat = 8
}
