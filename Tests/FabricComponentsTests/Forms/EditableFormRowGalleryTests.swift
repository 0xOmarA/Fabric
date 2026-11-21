import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Checks the editable row's slot order and height at each appearance and supported width.
@MainActor
struct EditableFormRowGalleryTests {
    /// Every active slot appears once at its own gap, including wrapped validation and a sheet's flush bottom edge.
    @Test(arguments: ComponentGalleryAppearance.allCases, [416.0, 496.0])
    func editedAndRefusedRowsLayOutOnlyTheVisibleSlots(appearance: ComponentGalleryAppearance, width: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let rowWidth = CGFloat(width)

        // Act
        let plain = Self.measure(style: .field, width: rowWidth, notes: [], appearance: native)
        let explained = Self.measure(style: .field, width: rowWidth, notes: [.help], appearance: native)
        let refused = Self.measure(style: .field, width: rowWidth, notes: [.validation, .help], appearance: native)
        let confirmation = Self.measure(style: .field, width: rowWidth, notes: [.confirmation, .validation, .help], appearance: native)
        let sheet = Self.measure(style: .sheetField, width: rowWidth, notes: [.validation], appearance: native)
        let sheetWithoutNotes = Self.measure(style: .sheetField, width: rowWidth, notes: [], appearance: native)

        // Assert
        #expect(plain == Measurement(size: CGSize(width: rowWidth, height: 74), field: 28, confirmation: nil, validation: nil, help: nil))
        #expect(explained == Measurement(size: CGSize(width: rowWidth, height: 100), field: 28, confirmation: nil, validation: nil, help: 68))
        #expect(refused == Measurement(size: CGSize(width: rowWidth, height: 148), field: 28, confirmation: nil, validation: 68, help: 116))
        #expect(confirmation == Measurement(size: CGSize(width: rowWidth, height: 210), field: 28, confirmation: 70, validation: 130, help: 178))
        #expect(sheet == Measurement(size: CGSize(width: rowWidth, height: 112), field: 28, confirmation: nil, validation: 68, help: nil))
        #expect(sheetWithoutNotes == Measurement(size: CGSize(width: rowWidth, height: 64), field: 28, confirmation: nil, validation: nil, help: nil))
    }

    /// The notes a caller can supply independently after the control.
    private enum Note: Hashable {
        /// A question with its own buttons.
        case confirmation
        /// A wrapped refusal or validation message.
        case validation
        /// The help under the final visible slot.
        case help
    }

    /// The row's intrinsic size and each active slot's upper edge.
    private struct Measurement: Equatable {
        /// Width and height the row reports to its parent.
        let size: CGSize
        /// The upper edge of the field.
        let field: CGFloat?
        /// The upper edge of the confirmation.
        let confirmation: CGFloat?
        /// The upper edge of the validation message.
        let validation: CGFloat?
        /// The upper edge of the help.
        let help: CGFloat?
    }

    /// Hosts the production row with fixed-size probes in place of text and native controls.
    private static func measure(style: LabeledFormRowStyle, width: CGFloat, notes: Set<Note>, appearance: NSAppearance) -> Measurement {
        let field = NSView()
        let confirmation = NSView()
        let validation = NSView()
        let help = NSView()
        let row = LabeledFormRow(
            style: style, label: Color.primary.frame(width: 140, height: 22),
            confirmation: notes.contains(.confirmation) ? Slot(view: confirmation).frame(width: 180, height: 56) : nil,
            validation: notes.contains(.validation) ? Slot(view: validation).frame(width: 180, height: 44) : nil,
            help: notes.contains(.help) ? Slot(view: help).frame(width: 140, height: 22) : nil
        ) {
            Slot(view: field).frame(width: width, height: 36)
        }
        let host = NSHostingController(rootView: row)
        let root = host.view
        root.appearance = appearance
        let measured = host.sizeThatFits(in: CGSize(width: width, height: 600))
        root.frame = CGRect(origin: .zero, size: measured)
        root.layoutSubtreeIfNeeded()
        return Measurement(
            size: measured, field: top(of: field, in: root), confirmation: top(of: confirmation, in: root),
            validation: top(of: validation, in: root), help: top(of: help, in: root)
        )
    }

    /// Converts a visible probe to coordinates measured from the row's top edge.
    private static func top(of slot: NSView, in root: NSView) -> CGFloat? {
        guard slot.isDescendant(of: root) else {
            return nil
        }
        let frame = slot.convert(slot.bounds, to: root)
        return root.isFlipped ? frame.minY : root.bounds.height - frame.maxY
    }

    /// A native probe that lets the test read the frame SwiftUI assigned.
    private struct Slot: NSViewRepresentable {
        /// The view being measured.
        let view: NSView

        /// Installs the same probe the fixture reads after layout.
        func makeNSView(context: Context) -> NSView { view }

        /// The probe carries no display data.
        func updateNSView(_ view: NSView, context: Context) {}
    }
}
