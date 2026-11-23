import AppKit
import FabricComponents
import Testing

/// The same backing plate frames resting, hovered, selected, attachment and loading cards.
@MainActor
struct SearchResultPlateGalleryTests {
    /// Reads the role tint and loading plate in all four appearances.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func resultPlatesShareTheirMeasuredOutline(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let states: [SearchResultPlateView.State] = [.resting, .hovered, .selected, .resting, .resting]
        let plateFrames = states.indices.map { CGRect(x: 10, y: 12 + $0 * 40, width: 260, height: 32) }
        let dark = appearance == .dark || appearance == .increasedDark
        let base: NSColor = dark ? .darkGray : .white
        let edge: NSColor = appearance.increasedContrast ? .labelColor : .separatorColor
        let size = CGSize(width: 280, height: 224)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let gallery = NSView(frame: CGRect(origin: .zero, size: size))
            for (index, state) in states.enumerated() {
                let plate = SearchResultPlateView(radius: index == 3 ? 8 : 10, stroke: 1, selectedStroke: 1.5) { _, state in
                    let tint = state == .selected ? NSColor.systemBlue.withAlphaComponent(0.18)
                        : state == .hovered ? NSColor.systemTeal.withAlphaComponent(0.10) : nil
                    return .init(fill: base, tint: tint, edge: state == .selected ? .systemBlue : edge)
                }
                plate.frame = plateFrames[index]
                plate.state = state
                gallery.addSubview(plate)
            }
            let badge = SearchResultBadge(font: .systemFont(ofSize: 10.5, weight: .semibold), radius: 8) { _ in
                (dark ? .black : .windowBackgroundColor, .labelColor)
            }
            badge.stringValue = "On server"
            badge.alignment = .center
            badge.frame = CGRect(x: 24, y: 20, width: 75, height: 16)
            gallery.addSubview(badge)
            let placeholder = SkeletonPlaceholderView(
                shapes: [], fade: .none, label: "Searching", frame: CGRect(x: 20, y: 176, width: 230, height: 24)
            ) { _ in .systemGray }
            placeholder.show([
                SkeletonPlaceholderShape(frame: CGRect(x: 0, y: 2, width: 20, height: 20), radius: 5),
                SkeletonPlaceholderShape(frame: CGRect(x: 30, y: 5, width: 98, height: 6), radius: 3),
                SkeletonPlaceholderShape(frame: CGRect(x: 30, y: 15, width: 170, height: 6), radius: 3),
            ], fade: .none, cornerCurve: .circular)
            gallery.addSubview(placeholder)
            return gallery
        })
        try FrameGalleryPicture.write(bitmap, named: "result-card-plates-\(appearance)")

        // Assert
        let chosen = try #require(bitmap.colorAt(x: 460, y: 232)?.usingColorSpace(.sRGB))
        #expect(chosen.blueComponent > chosen.redComponent)
        #expect(bitmap.colorAt(x: 2, y: 232)?.alphaComponent == 0)
        #expect(bitmap.colorAt(x: 460, y: 72)?.alphaComponent == 1)
    }
}
