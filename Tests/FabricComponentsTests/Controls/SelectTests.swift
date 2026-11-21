import AppKit
import FabricComponents
import Foundation
import Testing

/// The two measured select faces retain native tracking, choice state and accessibility.
@MainActor
struct SelectTests {
    /// The native picker sizes itself for the widest option and paints an exterior focus halo only while enabled.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func nativePickerMeasuresChoicesAndOwnsItsFocusHalo(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15)
        let wide = "A much longer option"
        let picker = MenuPickerView(glyph: nil, font: font) { _, enabled in
            [.font: font, .foregroundColor: enabled ? NSColor.white : NSColor.red]
        } colours: { _, focused in
            SelectColours(fill: .blue, edge: focused ? .magenta : .white, ink: .white, halo: .cyan)
        }
        picker.addItems(withTitles: [wide, "Off"])
        picker.selectItem(withTitle: "Off")

        // Act
        let visible = picker.intrinsicContentSize
        let canvas = CGSize(width: visible.width + 8, height: visible.height + 8)
        let before = try Self.sample(picker, canvas, appearance, y: 2)
        picker.setFocusDecoration(true)
        let focused = try Self.sample(picker, canvas, appearance, y: 2)
        picker.isEnabled = false
        let disabled = try Self.sample(picker, canvas, appearance, y: 2)

        // Assert
        let width = NSAttributedString(string: wide, attributes: [.font: font]).size().width
        #expect(visible == CGSize(width: (width + 47).rounded(.up), height: 36))
        #expect(picker.titleOfSelectedItem == "Off")
        #expect(picker.alignmentRectInsets.left == 4)
        #expect(before.last == 0 && focused == [0, 255, 255, 255] && disabled.last == 0)
    }

    /// The native command trigger is pressed only during the presenter call and never opens when disabled.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func commandSelectClearsPressAndKeepsItsSpokenValue(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let menu = CommandMenu([.command(NativeMenuCommand(id: "everyone", title: "Everyone", isSelected: true) {})])
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 15)
        let select = CommandSelectView(choice: "Everyone", choices: menu.native, label: "Audience", title: title, glyph: nil) { _, state in
            SelectColours(fill: state == .pressed ? .red : .blue, edge: .black, ink: .white)
        }
        var presentations = 0
        var pressFill: CGColor?
        var menuOrigin: CGPoint?
        select.menuPresenter = { native, point, view in
            if native === menu.native && view === select {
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

    /// A disabled, replaced or incorrectly indexed menu command fails without entering AppKit's tracking loop.
    @Test func menuRebindsItsSelectionAndAvailableActions() throws {
        // Arrange
        let actions = MenuTestActions()
        let model = CommandMenu([
            .command(NativeMenuCommand(id: "edit", title: "Edit", key: "e", isSelected: true) { actions.edit() }),
            .separator,
            .submenu(title: "More", entries: [.command(NativeMenuCommand(id: "remove", title: "Remove", perform: nil))]),
        ])

        // Act
        let edit = try #require(model.native.items.first)
        let remove = try #require(model.native.items.last?.submenu?.items.first)
        let action = try #require(edit.action)
        let invoked = NSApplication.shared.sendAction(action, to: edit.target, from: edit)
        model.show([.command(NativeMenuCommand(id: "remove", title: "Remove") { actions.remove() })])
        let newRemove = try #require(model.native.items.first)

        // Assert
        #expect(edit.state == .on && edit.keyEquivalent == "e" && edit.identifier?.rawValue == "edit")
        #expect(!remove.isEnabled && remove.target == nil)
        #expect(invoked && actions.values == ["Edit"])
        #expect(newRemove.isEnabled && newRemove.state == .off && newRemove.identifier?.rawValue == "remove")
        #expect(model.native.numberOfItems == 1)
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

/// Records commands invoked through AppKit without retaining a popup.
@MainActor
private final class MenuTestActions {
    /// The commands invoked in order.
    private(set) var values: [String] = []

    /// Records the edit command.
    func edit() { values.append("Edit") }

    /// Records the remove command.
    func remove() { values.append("Remove") }
}
