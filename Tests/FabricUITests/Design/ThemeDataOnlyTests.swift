import AppKit
import FabricUI
import Foundation
import Testing

/// `themeIsDataOnly` over W14.16's gallery (DESIGN.md 2.7, 2.7.5, principle 18): every band of every sheet, in light
/// and dark, drawn with Aubergine and again with a test theme bound for the drawing (`FabricTheme.$current`). The
/// shell's form over S1 and S2 is W14.3's (its row lists `themeIsDataOnly` over the shell, CR-W14-57).
@Suite
@MainActor
struct ThemeDataOnlyTests {
    /// With a test theme whose every [T] colour is a distinct test colour, every frame, hidden flag and text run of the
    /// sidecar is equal; every view colour that changes was a [T] role's Aubergine value and becomes that role's test
    /// value; every field and list wash records the theme it painted (Aubergine, then the test theme); every pixel that
    /// changes lies in a cell on a theme surface (the list pane, its pills, the field), in a field or wash view, in the
    /// caption strip the renderer draws, or in a view whose recorded colours changed; and a band with a theme surface
    /// or a theme-coloured view changes some pixel, so the test theme reached the drawing.
    @Test(arguments: ThemeSwapCase.all)
    func themeIsDataOnly(of render: ThemeSwapCase) throws {
        // Arrange
        let test = TestTheme.distinct()
        let aubergine = try GalleryRenderer.draw(render.sheet, appearance: render.appearance, band: render.band)
        let backgrounds = ThemeSwapCase.backgrounds(of: render.sheet, appearance: render.appearance)

        // Act
        let swapped = try FabricTheme.$current.withValue(test) {
            try GalleryRenderer.draw(render.sheet, appearance: render.appearance, band: render.band)
        }
        let comparison = try ThemeSwapComparison(aubergine: aubergine, swapped: swapped, test: test, backgrounds: backgrounds)

        // Assert
        #expect(comparison.layoutDifferences.isEmpty, "\(comparison.layoutDifferences.prefix(4))")
        #expect(comparison.unattributedColours.isEmpty, "\(comparison.unattributedColours.prefix(4))")
        #expect(comparison.strayPixels.isEmpty, "\(comparison.strayPixels.count) pixels changed outside the theme's places, first \(comparison.strayPixels.prefix(4)) in \(comparison.firstStrayPlace)")
        #expect(comparison.changedPixelCount > 0 || !comparison.hasThemeContent, "the test theme changed nothing in a band with theme content")
    }
}

/// One band of one sheet in light or dark.
struct ThemeSwapCase: Sendable, CustomTestStringConvertible {
    /// Every band of every sheet in light and dark.
    static let all = GalleryRenderCase.all.filter { [.light, .dark].contains($0.appearance) }.map {
        ThemeSwapCase(sheet: $0.sheet, appearance: $0.appearance, band: $0.band)
    }

    /// The sheet.
    let sheet: GallerySheet
    /// The appearance.
    let appearance: DesignAppearance
    /// The band.
    let band: GalleryBand

    /// The case as test reports name it.
    var testDescription: String {
        "\(sheet.rawValue) \(appearance.rawValue) \(band)"
    }

    /// Each cell's background by its state.
    @MainActor
    static func backgrounds(of sheet: GallerySheet, appearance: DesignAppearance) -> [String: GalleryBackground] {
        let cells = ComponentGallery.cells(of: sheet, appearance: appearance, options: GalleryRenderer.options(for: appearance))
        return Dictionary(cells.map { ($0.state, $0.background) }, uniquingKeysWith: { first, _ in first })
    }
}

/// What changed between a band drawn with Aubergine and with the test theme.
@MainActor
struct ThemeSwapComparison {
    /// Views whose frame, visibility or text differ, as "state class: before / after".
    let layoutDifferences: [String]
    /// Changed view colours that are not a [T] role's Aubergine value turned into its test value.
    let unattributedColours: [String]
    /// Changed pixels outside every place the theme may reach, in sheet points.
    let strayPixels: [CGPoint]
    /// The cell and the innermost view under the first stray pixel, for the failure message.
    let firstStrayPlace: String
    /// How many pixels changed.
    let changedPixelCount: Int
    /// Whether the band holds a theme surface or a view whose colours changed.
    let hasThemeContent: Bool

    /// Compares `aubergine` with `swapped`, both of the same band.
    init(aubergine: GalleryBandDrawing, swapped: GalleryBandDrawing, test: FabricTheme, backgrounds: [String: GalleryBackground]) throws {
        let before = try PixelGrid(aubergine.bitmap), after = try PixelGrid(swapped.bitmap)
        let themeBefore = Self.themeValues(of: .aubergine), themeAfter = Self.themeValues(of: test)
        var layout: [String] = [], unattributed: [String] = [], allowed: [CGRect] = [], fields: [CGRect] = []
        let region = aubergine.region
        let cellPairs = zip(aubergine.sidecar.cells, swapped.sidecar.cells).filter { region.intersects(Self.rect($0.0.frame)) }
        if aubergine.sidecar.cells.map(\.state) != swapped.sidecar.cells.map(\.state) {
            layout.append("cells \(aubergine.sidecar.cells.map(\.state)) / \(swapped.sidecar.cells.map(\.state))")
        }
        for (cell, other) in cellPairs {
            let frame = Self.rect(cell.frame)
            allowed.append(CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: GalleryRenderer.captionHeight + 5))
            if let background = backgrounds[cell.state], background != .card {
                allowed.append(frame)
            }
            if cell.views.count != other.views.count || cell.frame != other.frame {
                layout.append("\(cell.state): \(cell.views.count) views at \(cell.frame) / \(other.views.count) at \(other.frame)")
                continue
            }
            for (view, swappedView) in zip(cell.views, other.views) {
                if Self.layout(of: view) != Self.layout(of: swappedView) {
                    layout.append("\(cell.state) \(view.className): \(Self.layout(of: view)) / \(Self.layout(of: swappedView))")
                }
                if let field = view.field {
                    fields.append(Self.rect(view.frame))
                    if field.theme != FabricTheme.aubergine.name || swappedView.field?.theme != test.name {
                        unattributed.append("\(cell.state) \(view.className): field of \(field.theme) / \(swappedView.field?.theme ?? "none")")
                    }
                }
                let colours = Self.colours(of: view), swappedColours = Self.colours(of: swappedView)
                guard colours != swappedColours else {
                    continue
                }
                allowed.append(Self.rect(view.frame).insetBy(dx: -3, dy: -3))
                guard colours.count == swappedColours.count else {
                    unattributed.append("\(cell.state) \(view.className): \(colours) / \(swappedColours)")
                    continue
                }
                for (colour, swappedColour) in zip(colours, swappedColours) where colour != swappedColour {
                    if !themeBefore.contains(Self.rgb(colour)) || !themeAfter.contains(Self.rgb(swappedColour)) {
                        unattributed.append("\(cell.state) \(view.className): \(colour) / \(swappedColour)")
                    }
                }
            }
        }
        var stray: [CGPoint] = [], changed = 0, strayPlace = ""
        let places = allowed + fields
        let scale = CGFloat(aubergine.sidecar.scale)
        for y in 0..<min(before.height, after.height) {
            for x in 0..<min(before.width, after.width) where before.packed(x: x, y: y) != after.packed(x: x, y: y) {
                changed += 1
                let point = CGPoint(x: region.minX + (CGFloat(x) + 0.5) / scale, y: region.minY + (CGFloat(y) + 0.5) / scale)
                if !places.contains(where: { $0.contains(point) }) {
                    stray.append(point)
                    if stray.count == 1 {
                        strayPlace = Self.place(of: point, in: aubergine.sidecar)
                    }
                }
            }
        }
        if before.width != after.width || before.height != after.height {
            layout.append("bitmap \(before.width) x \(before.height) / \(after.width) x \(after.height)")
        }
        layoutDifferences = layout
        unattributedColours = unattributed
        strayPixels = stray
        firstStrayPlace = strayPlace
        changedPixelCount = changed
        hasThemeContent = allowed.count > cellPairs.count
    }

    /// The RGB parts of every [T] role of `theme` in each of the four appearances, as the sidecar writes them: a
    /// sheet in light also draws a mark in its Increase Contrast form beside the plain one.
    static func themeValues(of theme: FabricTheme) -> Set<String> {
        Set(ThemeColourRole.allCases.flatMap { role in
            DesignAppearance.allCases.map { appearance in
                let hex = String(FabricColor.resolved(role, in: appearance, theme: theme).hex, radix: 16, uppercase: true)
                return String(repeating: "0", count: max(0, 6 - hex.count)) + hex
            }
        })
    }

    /// The cell and the innermost view of `sidecar` holding `point`.
    static func place(of point: CGPoint, in sidecar: GallerySidecar) -> String {
        guard let cell = sidecar.cells.first(where: { rect($0.frame).contains(point) }) else {
            return "no cell"
        }
        let view = cell.views.last { rect($0.frame).contains(point) }
        return "\(cell.state) \(view?.className ?? "no view")"
    }

    /// A view's frame, visibility, alpha and text without colours.
    static func layout(of view: GallerySidecar.View) -> String {
        "\(view.className) \(view.frame) hidden \(view.hidden) alpha \(view.alpha) " + view.text.map { "\($0.string) \($0.font) \($0.size)" }.joined(separator: "|")
    }

    /// A view's layer, drawn and text colours.
    static func colours(of view: GallerySidecar.View) -> [String] {
        view.colours + view.text.map { "text " + $0.colour }
    }

    /// The RGB part of a recorded colour: its last word without the alpha byte.
    static func rgb(_ colour: String) -> String {
        String((colour.split(separator: " ").last ?? "").prefix(6))
    }

    /// A sidecar frame as a rectangle.
    static func rect(_ frame: GallerySidecar.Frame) -> CGRect {
        CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}
