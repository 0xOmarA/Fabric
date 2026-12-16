import AppKit
import FabricComponents
import Foundation
import Testing

/// The two measured select faces retain native tracking, choice state and accessibility.
@MainActor
struct SelectTests {

    /// The native command trigger is pressed only during the presenter call and never opens when disabled.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func commandSelectClearsPressAndKeepsItsSpokenValue(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Everyone", selected: true) {})
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 15)
        let select = CommandSelectView(choice: "Everyone", choices: menu, label: "Audience", title: title, glyph: nil) { _, state in
            SelectColours(fill: state == .pressed ? .red : .blue, edge: .black, ink: .white)
        }
        var presentations = 0
        var pressFill: CGColor?
        var menuOrigin: CGPoint?
        select.menuPresenter = { native, point, view in
            if native === menu && view === select {
                presentations += 1
            }
            pressFill = select.layer?.backgroundColor
            menuOrigin = point
        }

        // Act
        let size = CGSize(width: select.measuredWidth, height: 36)
        let rest = try Self.sample(select, size, appearance, y: 9)
        select.performClick(nil)
        let returnedFill = select.layer?.backgroundColor
        select.committedChoice = String(repeating: "Private channel ", count: 10)
        let cappedWidth = select.measuredWidth
        select.committedChoice = "Members"
        select.isEnabled = false
        select.performClick(nil)

        // Assert
        #expect(size.width < 224 && rest == [0, 0, 255, 255])
        #expect(cappedWidth == 224)
        #expect(presentations == 1 && !select.menuIsOpen)
        #expect(pressFill == NSColor.red.cgColor && returnedFill == NSColor.blue.cgColor)
        #expect(menuOrigin == CGPoint(x: 0, y: select.isFlipped ? select.bounds.maxY + 4 : -4))
        #expect(select.accessibilityRole() == .popUpButton && select.cell?.accessibilityLabel() == "Audience")
        #expect(select.accessibilityValue() as? String == "Members")
    }

    /// The held press uses its own face before activation, and a cancelled press returns to the reachable hover.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func commandSelectShowsDistinctHoverAndHeldPress(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let select = CommandSelectView(
            choice: "Everyone", choices: NSMenu(), label: "Audience", title: NSTextField(labelWithString: ""),
            glyph: nil
        ) { _, state in
            let fill: NSColor = switch state {
            case .rest: .blue
            case .hovered: .green
            case .pressed: .red
            }
            return SelectColours(fill: fill, edge: .black, ink: .white)
        }
        let size = CGSize(width: 160, height: 36)
        var popups = 0
        select.menuPresenter = { _, _, _ in popups += 1 }
        let cell = try #require(select.cell)

        // Act
        select.setHovered(true)
        let hover = try Self.sample(select, size, appearance, y: 9)
        cell.highlight(true, withFrame: select.bounds, in: select)
        let immediate = try #require(select.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
        let held = try Self.sample(select, size, appearance, y: 9)
        cell.highlight(false, withFrame: select.bounds, in: select)
        let returned = try Self.sample(select, size, appearance, y: 9)
        select.isEnabled = false
        let disabled = try Self.sample(select, size, appearance, y: 9)

        // Assert
        #expect(hover == [0, 255, 0, 255] && returned == hover)
        #expect(immediate.redComponent > 0.95 && immediate.greenComponent < 0.05)
        #expect(held == [255, 0, 0, 255] && disabled == [0, 0, 255, 255])
        #expect(popups == 0 && select.committedChoice == "Everyone")
    }

    /// A reused native item must keep its current handler alive, release the previous one and honour disabled state.
    @Test func aReboundItemOnlyRunsItsCurrentEnabledAction() throws {
        // Arrange
        let app = NSApplication.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        var chosen: [String] = []
        let item = NSMenuItem(title: "Move") { chosen.append("original") }
        menu.addItem(item)
        weak var original: AnyObject?

        // Act
        autoreleasepool {
            original = item.target
            menu.performActionForItem(at: 0)
            item.onChoose { chosen.append("replacement") }
        }
        menu.performActionForItem(at: 0)
        item.isEnabled = false
        let action = try #require(item.action)
        let dispatched = app.sendAction(action, to: item.target, from: item)

        // Assert
        #expect(dispatched)
        #expect(original == nil)
        #expect(chosen == ["original", "replacement"])
    }

    /// Reads a pixel away from the title or symbol.
    private static func sample(
        _ view: NSView, _ size: CGSize, _ appearance: ComponentGalleryAppearance, y: Int
    ) throws -> [UInt8] {
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        let offset = 2 * y * image.bytesPerRow + image.width / 2 * 4
        try #require(offset + 4 <= data.count)
        return Array(data[offset..<(offset + 4)])
    }
}
