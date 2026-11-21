import AppKit
import FabricComponents
import Testing

/// The split and single call commands retain the measured geometry and distinct on, pressed and menu looks.
@MainActor
struct CallControlGalleryTests {
    /// The call facts and menu state that affect the face.
    enum State: CaseIterable, Sendable {
        /// An available off command.
        case off
        /// A currently enabled device or media action.
        case on
        /// An unavailable command after a hold.
        case disabled
        /// A native press on the main part of the command.
        case pressed
        /// The open device menu.
        case menu
        /// A press on the device segment while its menu is open.
        case menuPressed
    }

    /// The larger and mini control widths preserve the device segment and pressing one part does not darken the other.
    @Test(arguments: State.allCases, ComponentGalleryAppearance.allCases)
    func callControlKeepsItsGeometryAndState(_ state: State, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let main = ActionButtonView()
        let chevron = ActionButtonView()
        let plate = CallSplitControl(shape: .large, main: main, chevron: chevron, chevronImage: nil) { _ in
            CallSplitColours(onPlate: .lightGray, offPlate: .darkGray, stage: .black, onInk: .black,
                             offInk: .white, disabledInk: .gray, pressed: .black.withAlphaComponent(0.24))
        }

        // Act
        plate.showFace(isOn: state == .on, enabled: state != .disabled, image: nil)
        plate.setPressed(state == .pressed, .main)
        plate.setPressed(state == .menuPressed, .chevron)
        plate.setOpen(state == .menu || state == .menuPressed, .chevron)
        let frames = try [CallSplitControl.Shape.large, .small].map { shape in
            plate.shape = shape
            let size = CGSize(width: plate.width, height: shape.side)
            _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in plate })
            return (shape, size, main.frame, chevron.frame)
        }

        // Assert
        #expect(!main.isEnabled == (state == .disabled))
        #expect(plate.look(of: .main) == (state == .pressed ? .pressed : .rest))
        let expected: CallSplitControl.SegmentLook = state == .menuPressed ? .openPressed : state == .menu ? .open : .rest
        #expect(plate.look(of: .chevron) == expected)
        for (shape, size, primary, secondary) in frames {
            #expect(size == (shape == .large ? CGSize(width: 77, height: 47) : CGSize(width: 64, height: 40)))
            #expect(primary.width == (shape == .large ? 42 : 35))
            #expect(secondary.minX - primary.maxX == 1)
            #expect(secondary.maxX == size.width)
        }
    }
}
