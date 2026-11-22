import AppKit
import FabricComponents
import Testing

/// The placement of native choice rows in all four appearances.
@MainActor
struct AppKitChoiceRowsGalleryTests {
    /// A radio, its title, help and chip keep the same spacing when help is absent.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func radioHelpAndChipsAlignToTheTitle(appearance: ComponentGalleryAppearance, showsHelp: Bool) throws {
        // Arrange
        let row = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: showsHelp ? 50 : 30))
        let native = try #require(NSAppearance(named: appearance.appearance))
        row.appearance = native
        let mark = ChoiceMarkView(variant: .preferences(.radio), isOn: showsHelp, label: "Choice", palette: .init(on: .black, off: .white, edge: .gray, ink: .white))
        let title = Self.box(width: 140, height: 14)
        let help = showsHelp ? Self.box(width: 160, height: 18) : nil
        let chip = Self.box(width: 80, height: 10)
        let accessory = NSStackView(views: [chip])

        // Act
        AppKitChoiceRows.installRadio(in: row, mark: mark, side: 13, gap: 13, label: title, capHeight: 10, help: help, accessory: accessory)
        row.layoutSubtreeIfNeeded()
        let titleFrame = Self.frame(title, in: row)
        let helpFrame = help.map { Self.frame($0, in: row) }
        let chipFrame = Self.frame(chip, in: row)

        // Assert
        #expect(mark.frame.minX == 0 && mark.frame.size == CGSize(width: 13, height: 13))
        #expect(titleFrame.minX == 26 && chipFrame.minX == 26)
        #expect(helpFrame == (showsHelp ? CGRect(x: 26, y: 16, width: 160, height: 18) : nil))
        #expect(chipFrame.minY - (helpFrame ?? titleFrame).maxY == 6)
    }

    /// A switch keeps its trailing position and only the symbol variant reserves leading space.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func switchStaysTrailingWithOrWithoutASymbol(appearance: ComponentGalleryAppearance, hasSymbol: Bool) throws {
        // Arrange
        let row = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 34))
        // A form column pins its rows' width; the switch's text now fills the row up to the switch.
        row.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let native = try #require(NSAppearance(named: appearance.appearance))
        row.appearance = native
        let title = Self.box(width: 140, height: 14)
        let help = Self.box(width: 160, height: 18)
        let toggle = Self.box(width: 54, height: 30)
        let symbol = hasSymbol ? Self.box(width: 18, height: 18) : nil

        // Act
        AppKitChoiceRows.installSwitch(in: row, symbol: symbol, title: title, help: help, toggle: toggle)
        row.layoutSubtreeIfNeeded()

        // Assert
        let leading: CGFloat = hasSymbol ? 26 : 0
        #expect(Self.frame(title, in: row) == CGRect(x: leading, y: 0, width: 140, height: 14))
        #expect(Self.frame(help, in: row) == CGRect(x: leading, y: 16, width: 160, height: 18))
        #expect(Self.frame(toggle, in: row) == CGRect(x: 246, y: 2, width: 54, height: 30))
    }

    /// Supplies a fixed-size text or control stand-in for the layout constraints.
    private static func box(width: CGFloat, height: CGFloat) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: width), view.heightAnchor.constraint(equalToConstant: height)])
        return view
    }

    /// Converts a view's bounds to the row's top-leading coordinates.
    private static func frame(_ view: NSView, in row: NSView) -> CGRect {
        let box = view.convert(view.bounds, to: row)
        return CGRect(x: box.minX, y: row.bounds.height - box.maxY, width: box.width, height: box.height)
    }
}
