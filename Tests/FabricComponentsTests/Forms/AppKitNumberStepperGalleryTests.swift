import AppKit
import FabricComponents
import Testing

/// The C66 arrows share the integer field's row and use its inclusive bounds.
@MainActor
struct AppKitNumberStepperGalleryTests {
    /// Both bounds retain an ordinary 45.5 pt input row with the native arrows beside it.
    @Test(arguments: ComponentGalleryAppearance.allCases, [-100, 80])
    func integerFieldKeepsItsBoundsAndAccessoryPlacement(appearance: ComponentGalleryAppearance, level: Int) throws {
        // Arrange
        let field = NSTextField(string: String(level))
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 45.5).isActive = true
        var values: [String] = []
        let stepper = AppKitNumberStepper(label: "Power level", range: -100...80, value: field.stringValue) { values.append($0) }
        let row = AppKitFormLayout.inputRow(field: field, accessory: stepper)
        let size = CGSize(width: 280, height: 45.5)
        row.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        let action = try #require(stepper.action)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        stepper.update(from: level == 80 ? "81" : "-101")
        NSApplication.shared.sendAction(action, to: stepper.target, from: stepper)

        // Assert
        #expect(image.pixelsHigh == 91 && field.frame.height == 45.5)
        #expect(stepper.frame.minX - field.frame.maxX == 8)
        #expect(stepper.minValue == -100 && stepper.maxValue == 80 && !stepper.valueWraps)
        #expect(values == [String(level)])
    }
}
