package import AppKit
package import Foundation

/// Renders the component gallery offscreen (DESIGN.md 5.4): each sheet in a window that is never ordered onto the
/// screen, drawn with `cacheDisplay(in:to:)` into a 2x bitmap, converted to sRGB and written as a PNG with a sidecar
/// JSON beside it. Nothing reads the screen and nothing asks for a permission.
///
/// Files are named as the render matrix names them:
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

    /// Renders `sheet` in `appearance` into `folder`.
    package static func render(_ sheet: GallerySheet, appearance: DesignAppearance, into folder: URL) throws(GalleryRenderError) -> GalleryRender {
        let options = options(for: appearance)
        let cells = ComponentGallery.cells(of: sheet, appearance: appearance, options: options)
        let layout = SheetLayout(cells: cells, width: sheetWidth, cellWidth: cellWidth, padding: padding, captionHeight: captionHeight)
        let sheetView = GallerySheetView(frame: CGRect(origin: .zero, size: layout.size))
        let window = NSWindow(contentRect: sheetView.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = sheetView
        for (cell, frame) in zip(cells, layout.cellFrames) {
            sheetView.add(cell, in: frame)
        }
        window.layoutIfNeeded()
        sheetView.layoutSubtreeIfNeeded()
        for cell in cells {
            cell.view.layoutSubtreeIfNeeded()
        }
        sheetView.displayIfNeeded()
        guard !window.isVisible else {
            throw .windowShown
        }
        let bitmap = try snapshot(sheetView)
        let name = "\(sheet.rawValue).\(appearance.isDark ? "dark" : "light").\(appearance.isHighContrast ? "high" : "standard")"
            + ".\(Int(layout.size.width))x\(Int(layout.size.height))"
        let directory = folder.appending(path: "gallery", directoryHint: .isDirectory)
        let png = directory.appending(path: name + ".png")
        let sidecarURL = directory.appending(path: name + ".json")
        let sidecar = GallerySidecar(
            sheet: sheet.rawValue, appearance: appearance.rawValue, options: GallerySidecar.Options(options), scale: bitmap.rep.pixelsWide / max(1, Int(layout.size.width)),
            size: GallerySidecar.Size(layout.size), cells: zip(cells, layout.cellFrames).map { cell, frame in
                GallerySidecar.Cell(state: cell.state, frame: GallerySidecar.Frame(frame), views: GallerySidecar.views(in: cell.view, root: sheetView, appearance: appearance))
            })
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bitmap.png.write(to: png)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(sidecar).write(to: sidecarURL)
        } catch {
            throw .write(png.path(percentEncoded: false), String(describing: error))
        }
        window.contentView = nil
        window.close()
        return GalleryRender(sheet: sheet, appearance: appearance, png: png, sidecarURL: sidecarURL, sidecar: sidecar, bitmap: bitmap.rep)
    }

    /// Draws `view` into a bitmap at the window's backing scale (2 on this Mac's Retina display) and converts it to
    /// sRGB.
    private static func snapshot(_ view: NSView) throws(GalleryRenderError) -> RenderedBitmap {
        let srgb = try bitmap(of: view)
        guard let png = srgb.representation(using: .png, properties: [:]) else {
            throw .bitmap
        }
        return RenderedBitmap(rep: srgb, png: png)
    }

    /// `view` cached into a bitmap at its window's backing scale and converted to sRGB, with AppKit's labels made ready
    /// first so their text draws once (`OffscreenLabels`) and label roles on glass drawn at full opacity
    /// (`OffscreenGlass`), as DESIGN.md 5.4 makes every render.
    package static func bitmap(of view: NSView) throws(GalleryRenderError) -> NSBitmapImageRep {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw .bitmap
        }
        OffscreenLabels.prepareForCaching(view)
        OffscreenGlass.prepareForCaching(view)
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let srgb = rep.converting(to: .sRGB, renderingIntent: .default) else {
            throw .bitmap
        }
        return srgb
    }
}

/// A bitmap and its PNG data.
@MainActor
private struct RenderedBitmap {
    /// The sRGB bitmap.
    let rep: NSBitmapImageRep
    /// The PNG.
    let png: Data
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
    /// The rendered sRGB bitmap.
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
}

/// Where each cell of a sheet goes: cells flow left to right in columns of `cellWidth`, a wide cell takes a row.
@MainActor
private struct SheetLayout {
    /// Each cell's frame in the sheet (flipped: y down), caption included.
    let cellFrames: [CGRect]
    /// The sheet's size.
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
        size = CGSize(width: width, height: y + rowHeight + padding)
    }
}

/// The sheet: the window background with every cell's background, caption and component.
private final class GallerySheetView: NSView {
    /// Sheets lay out top to bottom.
    override var isFlipped: Bool {
        true
    }

    /// Adds `cell` in `frame`: its background, its caption above, its component centred below.
    func add(_ cell: GalleryCell, in frame: CGRect) {
        let background = GalleryCellBackground(frame: frame, background: cell.background)
        addSubview(background)
        let caption = NSTextField(labelWithString: cell.state)
        caption.font = FabricFont.font(.searchMeta)
        caption.textColor = FabricColor.color(.secondaryLabel)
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
        FabricColor.color(.overlayOpaque).setFill()
        dirtyRect.fill()
    }
}

/// A cell's background.
private final class GalleryCellBackground: NSView {
    /// What it stands for.
    let background: GalleryBackground

    /// A background of `background`.
    init(frame: CGRect, background: GalleryBackground) {
        self.background = background
        super.init(frame: frame)
    }

    /// Backgrounds are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Fills the cell.
    override func draw(_ dirtyRect: NSRect) {
        background.colour.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}
