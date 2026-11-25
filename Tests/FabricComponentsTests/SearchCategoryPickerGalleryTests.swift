import AppKit
import FabricComponents
import Testing

/// Measures the native search category control and exercises its menu in isolation.
@MainActor
struct SearchCategoryPickerGalleryTests {
    /// The menu covers a known, loading, bounded and zero count in the same search.
    static let choices = [
        SearchCategoryChoice(name: "Messages", menuTitle: "Messages 248"),
        SearchCategoryChoice(name: "Files", menuTitle: "Files …"),
        SearchCategoryChoice(name: "Conversations", menuTitle: "Conversations 1,000+"),
        SearchCategoryChoice(name: "People", menuTitle: "People 0"),
    ]

    /// A blank, squeezed or unreadable closed category fails in any appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theClosedPickerFitsItsCategoryAndPaintsInEachAppearance(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let picker = SearchCategoryPicker(accessibilityName: "Result categories")
        let symbol = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)

        // Act
        picker.show(Self.choices, selected: 0, symbol: symbol)
        let size = picker.intrinsicContentSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in picker })
        let pixels = (0..<bitmap.pixelsWide).compactMap { bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2) }

        // Assert
        #expect(size.height == 28)
        #expect(size.width > 80)
        #expect(pixels.contains { $0.alphaComponent > 0.5 })
        #expect((picker.cell as? NSPopUpButtonCell)?.menuItem?.title == "Messages")
        #expect(picker.cell?.accessibilityRole() == .menuButton)
        #expect(picker.cell?.accessibilityLabel() == "Result categories")
        #expect(picker.cell?.accessibilityValue() as? String == "Messages")
        #expect(!picker.acceptsFirstMouse(for: nil))
    }

    /// A123: with the filter chips' look the closed control is a chip of the shown category: as wide as the chip of its
    /// words with a chevron, whatever the longest menu entry, its chevron 5 pt after the words as on From and In.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theChipLookDrawsTheShownCategoryAsAFilterChip(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let face = SearchFilterChipFace(
            metrics: .init(inset: 10, symbol: 16, symbolGap: 6, mark: 9, disclosureGap: 5, removalGap: 6, radius: 6, stroke: 1), font: font)
        let look = SearchCategoryChipLook(
            face: face, height: 28, colours: { _ in SearchCategoryChipColours(ink: .labelColor, fill: .controlBackgroundColor, edge: .separatorColor) },
            chevron: { _ in NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil) })
        let symbol = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
        let long = SearchCategoryChoice(name: "Conversations", menuTitle: "Conversations 1,000,000+ and more")
        let picker = SearchCategoryPicker(accessibilityName: "Result categories")
        let longMenu = SearchCategoryPicker(accessibilityName: "Result categories")
        picker.chipLook = look
        longMenu.chipLook = look

        // Act
        picker.show(Self.choices, selected: 0, symbol: symbol)
        longMenu.show([Self.choices[0], Self.choices[1], long, Self.choices[3]], selected: 0, symbol: symbol)
        let size = picker.intrinsicContentSize
        let slots = face.slots(words: "Messages", end: .disclosure, in: CGRect(origin: .zero, size: size), rightToLeft: false)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in picker })
        try FrameGalleryPicture.write(bitmap, named: "search-category-chip-\(appearance)")

        // Assert
        #expect(size == CGSize(width: ceil(face.width(words: "Messages", end: .disclosure)), height: 28))
        #expect(longMenu.intrinsicContentSize == size)
        #expect(abs((slots.mark?.minX ?? 0) - slots.words.maxX - 5) < 0.5)
        #expect(!picker.isBordered)
        #expect(picker.cell?.accessibilityValue() as? String == "Messages")
    }

    /// A hidden category, lost native action, duplicated checkmark, or stale count fails.
    @Test func theMenuKeepsFourReachableCountsAndAppliesItsNativeAction() throws {
        // Arrange
        let picker = SearchCategoryPicker(accessibilityName: "Result categories")
        picker.show(Self.choices, selected: 0, symbol: nil)
        let menu = try #require(picker.menu)
        let files = try #require(menu.items.first { $0.title == "Files …" })
        var selected = [Int]()
        picker.chosen = { selected.append($0) }

        // Act
        let before = menu.items.filter { !$0.isHidden }.map(\.title)
        menu.performActionForItem(at: menu.index(of: files))
        let updated = Self.choices.map { choice in
            choice.name == "Files" ? SearchCategoryChoice(name: "Files", menuTitle: "Files 12") : choice
        }
        picker.show(updated, selected: 1, symbol: nil)

        // Assert
        #expect(before == ["Messages 248", "Files …", "Conversations 1,000+", "People 0"])
        #expect(menu.items.filter { !$0.isHidden && $0.isEnabled }.map(\.title)
            == ["Messages 248", "Files 12", "Conversations 1,000+", "People 0"])
        #expect(selected == [1])
        #expect(picker.menu === menu)
        #expect(files.title == "Files 12")
        #expect(menu.items.filter { $0.state == .on } == [files])
        #expect(picker.cell?.accessibilityValue() as? String == "Files")
    }
}
