import AppKit
import FabricComponents
import Testing

/// Geometry and interaction witnesses for the Settings selection plate.
@MainActor
struct SettingsRowPlateGalleryTests {
    /// The three different row pitches and horizontal placements.
    nonisolated static let variants: [SettingsRowPlate.Variant] = [.navigation, .listCard, .securityDevice]

    /// A misplaced 32 pt navigation row, an inset-card blank band, or an edge-covering security selection fails.
    @Test(arguments: SettingsRowPlateGalleryTests.variants)
    func eachSettingsRowKeepsItsOwnPlateBounds(variant: SettingsRowPlate.Variant) {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 221, height: 52)
        let expected: CGRect
        let radius: CGFloat
        switch variant {
        case .navigation:
            expected = CGRect(x: 16, y: 2, width: 205, height: 28)
            radius = 4
        case .listCard:
            expected = CGRect(x: 0, y: 2, width: 221, height: 48)
            radius = 6
        case .securityDevice:
            expected = CGRect(x: 4, y: 2, width: 213, height: 48)
            radius = 8
        }

        // Act
        let frame = variant.frame(in: bounds)

        // Assert
        #expect(frame == expected)
        #expect(variant.radius == radius)
    }

    /// Hover cannot wash out the selection, and focus on an Add Account command never paints a chosen row.
    @Test(arguments: SettingsRowPlateGalleryTests.variants, ComponentGalleryAppearance.allCases)
    func hoverSelectedInactiveAndKeyboardInkStayDistinct(
        variant: SettingsRowPlate.Variant, appearance: ComponentGalleryAppearance
    ) throws {
        // Arrange
        let size = CGSize(width: 221, height: 52)
        let palette = SettingsRowPlate.Palette(
            hover: Self.ink(30), selected: Self.ink(80), inactive: Self.ink(130),
            selectedFocus: Self.ink(170), commandHalo: Self.ink(200), commandLine: Self.ink(230))
        let states: [(SettingsRowPlate.State, UInt8)] = [
            (.hovered, 30), (.selected(active: true, keyboard: false), 80), (.selected(active: false, keyboard: false), 130),
            (.selected(active: true, keyboard: true), 80),
        ]
        let view = SettingsRowPlateView(variant: variant, state: .rest, palette: palette)

        // Act
        let renders = try states.map { state, _ in
            view.show(variant: variant, state: state, palette: palette)
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
            return try #require(bitmap.cgImage)
        }
        let picked = SettingsRowPlate.State.pick(chosen: true, active: false, hovered: true, focused: true)
        let command = SettingsRowPlate.State.pick(chosen: false, hovered: true, focused: true, command: true)
        let plate = variant.frame(in: CGRect(origin: .zero, size: size))
        let focusX = Int(plate.minX + SettingsRowPlate.Variant.selectedOutline)
        let focus = try #require(renders.last)
        view.show(variant: .navigation, state: command, palette: palette)
        let commandBitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let commandImage = try #require(commandBitmap.cgImage)

        // Assert
        for (specimen, image) in zip(states, renders) {
            #expect(try Self.red(image, x: 120, y: 14) == specimen.1)
        }
        #expect(picked == .selected(active: false, keyboard: false))
        #expect(command == .command(hovered: true))
        #expect(try Self.red(focus, x: focusX, y: 14) == 170)
        #expect(try Self.red(commandImage, x: 17, y: 14) == 200)
        #expect(try Self.red(commandImage, x: 120, y: 14) == 30)
        #expect(view.hitTest(NSPoint(x: 120, y: 14)) == nil)
    }

    /// Identifiable sRGB ink for the fixture's role.
    private static func ink(_ red: UInt8) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
    }

    /// Reads the gallery bitmap in AppKit coordinates.
    private static func red(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let data = try #require(image.dataProvider?.data as Data?)
        let offset = (image.height - 1 - y * 2) * image.bytesPerRow + x * 2 * 4
        return data[offset]
    }
}
