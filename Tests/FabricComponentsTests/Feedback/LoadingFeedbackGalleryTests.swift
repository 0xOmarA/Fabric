import AppKit
import FabricComponents
import Testing

/// The same static skeleton and indeterminate arc used by shipped AppKit and SwiftUI placements.
@MainActor
struct LoadingFeedbackGalleryTests {
    /// Fails if the arc disappears, uses the wrong measure, or keeps rotating under Reduce Motion.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func indeterminateArcRestsWithoutLosingItsShape(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 16, height: 16)
        let colour = Self.arcInk(appearance)
        let indicator = ProgressArcView(side: size.width, animates: true, ink: { _ in colour })

        // Act
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in indicator })
        let live = indicator.shapeLayer.animation(forKey: ProgressArcView.animationKey)
        let before = try #require(indicator.shapeLayer.path?.boundingBoxOfPath)
        indicator.animates = false
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in indicator })
        let after = try #require(indicator.shapeLayer.path?.boundingBoxOfPath)
        let resting = indicator.shapeLayer.animation(forKey: ProgressArcView.animationKey)
        indicator.animates = true

        // Assert
        #expect(indicator.intrinsicContentSize == size && indicator.bounds.size == size)
        #expect(abs(before.minX - 1) <= 0.1 && abs(before.maxY - 15) <= 0.1)
        #expect(before.maxX > 11 && before.maxX < 14 && after == before)
        #expect(abs((live?.duration ?? 0) - 0.8) <= 0.001)
        #expect(resting == nil && indicator.shapeLayer.animation(forKey: ProgressArcView.animationKey) != nil)
        #expect(indicator.shapeLayer.lineCap == .round && indicator.shapeLayer.lineWidth == 2)
        #expect(indicator.shapeLayer.strokeColor == colour.cgColor)
        #expect(!indicator.isAccessibilityElement())
    }

    /// Fails if a loading surface changes any reserved frame, animates its placeholders, or reads every shape separately.
    @Test(arguments: SkeletonPlaceholderFade.allCases, ComponentGalleryAppearance.allCases)
    func skeletonReservesTheSameGeometryWithoutShimmer(_ fade: SkeletonPlaceholderFade, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 140, height: 100)
        let block = CGRect(x: 16, y: 0, width: 24, height: 24)
        let bar = CGRect(x: 52, y: 20, width: 68, height: 8)
        let tile = CGRect(x: 16, y: 60, width: 36, height: 36)
        let ink = Self.arcInk(appearance)
        let view = SkeletonPlaceholderView(
            shapes: [.init(frame: block, radius: 6), .init(frame: bar, radius: 4), .init(frame: tile, radius: 10)],
            fade: fade, label: "Loading messages", frame: CGRect(origin: .zero, size: size), ink: { _ in ink })

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let layers = view.placeholderLayers

        // Assert
        #expect(bitmap.pixelsHigh == 200 && bitmap.pixelsWide == 280)
        #expect(view.isAccessibilityElement() && view.accessibilityRole() == .group && view.accessibilityLabel() == "Loading messages")
        #expect(view.subviews.isEmpty)
        #expect(layers.map(\.frame) == [block, bar, tile])
        #expect(layers.map(\.cornerRadius) == [6, 4, 10])
        #expect(layers.allSatisfy { $0.cornerCurve == .continuous && $0.backgroundColor == ink.cgColor })
        #expect(layers.allSatisfy { $0.animationKeys()?.isEmpty != false })
        let expected: [Float] = fade == .none ? [1, 1, 1] : [1, 0.85, 0.55]
        #expect(zip(layers, expected).allSatisfy { abs($0.0.opacity - $0.1) <= 0.001 })
    }

    /// Search draws Slack's skeleton message card at its fixed geometry with pulsing bars and a still avatar, while room
    /// lists retain their percentage widths.
    @Test(arguments: SkeletonPlaceholderRow.Placement.allCases, ComponentGalleryAppearance.allCases)
    func loadingRowsKeepTheirGeometryWhenTheColumnNarrows(
        _ placement: SkeletonPlaceholderRow.Placement, _ appearance: ComponentGalleryAppearance
    ) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let fill: NSColor = dark ? .windowBackgroundColor : .white
        let ink: NSColor = dark ? NSColor(white: 0.39, alpha: 1) : NSColor(white: 0.8, alpha: 1)
        let search = placement == .searchResult
        let plate = search ? SearchResultPlateView(radius: 10, stroke: 1, selectedStroke: 1.5) { _, _ in
            .init(fill: fill, tint: nil, edge: .separatorColor)
        } : nil
        let row = SkeletonPlaceholderRow(placement, plate: plate) { _ in ink }
        let wide = CGSize(width: 520, height: placement.height)
        row.frame.size = wide
        row.layoutSubtreeIfNeeded()
        let drawing = try #require(row.subviews.compactMap { $0 as? SkeletonPlaceholderView }.first)
        let wideLayers = drawing.placeholderLayers
        let wideBars = wideLayers.dropFirst().map(\.frame.width)

        // Act
        for width in [wide.width, 180] {
            let size = CGSize(width: width, height: placement.height)
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
            try FrameGalleryPicture.write(bitmap, named: "loading-row-\(placement)-\(Int(width))-\(appearance)")
        }
        let narrowLayers = drawing.placeholderLayers
        let narrowBars = narrowLayers.dropFirst().map(\.frame.width)

        // Assert
        #expect(row.frame.size == CGSize(width: 180, height: search ? 154.5 : 64))
        if search {
            let card: [CGRect] = [
                CGRect(x: 17, y: 22, width: 160, height: 8), CGRect(x: 17, y: 43.5, width: 36, height: 36),
                CGRect(x: 61, y: 48.5, width: 120, height: 8), CGRect(x: 189, y: 48.5, width: 80, height: 8),
                CGRect(x: 61, y: 71, width: 160, height: 8), CGRect(x: 225, y: 71, width: 160, height: 8), CGRect(x: 389, y: 71, width: 160, height: 8),
                CGRect(x: 61, y: 93.5, width: 80, height: 8), CGRect(x: 145, y: 93.5, width: 80, height: 8),
                CGRect(x: 61, y: 124, width: 80, height: 8), CGRect(x: 157, y: 124, width: 80, height: 8),
            ]
            let pulsing = narrowLayers.map { $0.animation(forKey: "fabric.skeleton.pulse") != nil }
            let moves = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            #expect(wideLayers.map(\.frame) == card && narrowLayers.map(\.frame) == card)
            #expect(narrowLayers.map(\.cornerRadius) == [4, 12] + Array(repeating: 4, count: 9))
            #expect(pulsing == [moves, false] + Array(repeating: moves, count: 9), "\(pulsing)")
        } else {
            #expect(wideBars == [176, 308])
            #expect(narrowBars == [40, 70])
            #expect(narrowLayers.map(\.frame.minY) == [14, 20, 36])
            #expect(narrowLayers.map(\.cornerRadius) == [8, 4, 4])
        }
        #expect(narrowLayers.allSatisfy { $0.cornerCurve == (search ? .circular : .continuous) && $0.opacity == 1 })
        #expect(wideLayers.map(ObjectIdentifier.init) == narrowLayers.map(ObjectIdentifier.init))
        #expect(plate == nil || plate?.frame == row.bounds)
        #expect(!row.isAccessibilityElement() && !drawing.isAccessibilityElement())
    }

    /// Four distinctive stable values supplied by a host that resolves appearance outside the kit.
    private static func arcInk(_ appearance: ComponentGalleryAppearance) -> NSColor {
        switch appearance {
        case .light: .blue
        case .dark: .cyan
        case .increasedLight: .black
        case .increasedDark: .white
        }
    }
}
