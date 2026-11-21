import AppKit
import FabricComponents
import Foundation
import Testing

/// The same decoration used by a native button, a row and a selected control.
@MainActor
struct InteractionTreatmentTests {
    /// Every phase has a distinct sample so falling through to another phase fails.
    @Test(arguments: ComponentGalleryAppearance.allCases, InteractionPlate.allCases)
    func plateKeepsTheExpectedPrecedenceAndClipping(appearance: ComponentGalleryAppearance, phase: InteractionPlate) throws {
        // Arrange
        let sample = InteractionSample()
        let state: InteractionState = switch phase {
        case .rest: InteractionState()
        case .hovered: InteractionState(isHovered: true)
        case .pressed: InteractionState(isHovered: true, isPressed: true)
        case .selected: InteractionState(isHovered: true, isPressed: true, selection: .key)
        case .selectedInactive: InteractionState(isHovered: true, isPressed: true, selection: .inactive)
        case .disabled: InteractionState(isEnabled: false, isHovered: true, isPressed: true, selection: .key, isFocused: true)
        }

        // Act
        let bitmap = try sample.bitmap(state, appearance: appearance)
        let plate = try Self.pixel(bitmap, x: 24, y: 22)
        let corner = try Self.pixel(bitmap, x: 10, y: 10)
        let outside = try Self.pixel(bitmap, x: 9, y: 22)

        // Assert
        #expect(state.plate == phase)
        #expect(plate == sample.expected(phase))
        #expect(corner.last == 0)
        #expect(outside.last == 0)
    }

    /// A focused selected row keeps its selected fill. Reuse drops the line and halo without changing the plate bounds.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func focusSharesThePlatePathAndClearsWhenTheActionIsDisabled(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let sample = InteractionSample()

        // Act
        let focused = try sample.bitmap(InteractionState(selection: .key, isFocused: true), appearance: appearance)
        let disabled = try sample.bitmap(InteractionState(isEnabled: false, selection: .key, isFocused: true), appearance: appearance)
        let centre = try Self.pixel(focused, x: 24, y: 22)
        let edge = try Self.pixel(focused, x: 9, y: 22)
        let halo = try Self.pixel(focused, x: 6, y: 22)
        let clearedEdge = try Self.pixel(disabled, x: 9, y: 22)
        let clearedHalo = try Self.pixel(disabled, x: 6, y: 22)

        // Assert
        #expect(centre == sample.expected(.selected))
        #expect(edge == [255, 255, 255, 255])
        #expect(halo == [0, 255, 255, 255])
        #expect(clearedEdge.last == 0 && clearedHalo.last == 0)
        #expect(sample.plate.frame == sample.plateBounds)
    }

    /// Reads the tagged RGBA pixels at 2x with no AppKit profile conversion.
    private static func pixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> [UInt8] {
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        let offset = 2 * y * image.bytesPerRow + 8 * x
        try #require(offset + 4 <= data.count)
        return Array(data[offset..<(offset + 4)])
    }
}

/// Mounts one interaction treatment with enough room for its outside focus decoration.
@MainActor
private final class InteractionSample {
    /// The surface's fixed measure.
    let plateBounds = CGRect(x: 10, y: 10, width: 40, height: 24)
    /// The same layer stays attached over every update.
    let plate = InteractionTreatmentLayer()
    /// An offscreen host with no focus or click target of its own.
    private let host = NSView()
    /// The face and its two measured outside focus lines.
    private let geometry = InteractionGeometry(radius: 6, continuous: false, focus: InteractionFocusGeometry(width: 2, inset: -1, halo: 4))

    /// Mounts the layer once, as a row or control would.
    init() {
        host.wantsLayer = true
        host.layer?.addSublayer(plate)
    }

    /// Renders the reachable appearance of the mounted treatment.
    func bitmap(_ state: InteractionState, appearance: ComponentGalleryAppearance) throws -> NSBitmapImageRep {
        plate.show(in: plateBounds, geometry: geometry, state: state) { phase in
            let fill: NSColor = switch phase {
            case .rest: .black
            case .hovered: .magenta
            case .pressed: .red
            case .selected: .blue
            case .selectedInactive: .green
            case .disabled: .yellow
            }
            return InteractionColours(fill: fill, focus: .white, halo: .cyan)
        }
        return try #require(ComponentGallery.bitmap(size: CGSize(width: 60, height: 44), appearance: appearance) { _ in host })
    }

    /// Independent expected RGBA values for the state palette.
    func expected(_ phase: InteractionPlate) -> [UInt8] {
        switch phase {
        case .rest: [0, 0, 0, 255]
        case .hovered: [255, 0, 255, 255]
        case .pressed: [255, 0, 0, 255]
        case .selected: [0, 0, 255, 255]
        case .selectedInactive: [0, 255, 0, 255]
        case .disabled: [255, 255, 0, 255]
        }
    }
}
