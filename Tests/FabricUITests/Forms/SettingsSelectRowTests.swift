import AppKit
import SwiftUI
import Testing

@testable import FabricUI

/// Geometry of the Settings rows that place the same select under different titles.
@MainActor
struct SettingsSelectRowTests {
    /// The section supplies its own title. A missing field label, a repeated section title, or help that occupies
    /// no room fails the row-height checks. Both rows must continue to host the native select.
    @Test(arguments: DesignAppearance.allCases)
    func fieldAndSectionSelectsReserveOnlyTheTextTheyDisplay(appearance: DesignAppearance) throws {
        // Arrange
        let label = "Camera"
        let items = ["Automatic", "Desk"]
        let help = "Choose a camera for calls."
        let field = PrefsPopUpRow(label, items: items, selection: .constant(1), help: help)
        let section = SectionPopUpRow(label: label, items: items, selection: .constant(1), help: help)
        let plainSection = SectionPopUpRow(label: label, items: items, selection: .constant(1), help: nil)

        // Act
        let fieldRow = try Self.measure(field, in: appearance)
        let sectionRow = try Self.measure(section, in: appearance)
        let plainRow = try Self.measure(plainSection, in: appearance)

        // Assert
        #expect(fieldRow.height - sectionRow.height > 16 && fieldRow.height - sectionRow.height < 34)
        #expect(sectionRow.height - plainRow.height > 16 && sectionRow.height - plainRow.height < 34)
        for row in [fieldRow, sectionRow, plainRow] {
            #expect(row.items == items)
            #expect(row.selected == "Desk")
            #expect(abs(row.selectSize.width - plainRow.selectSize.width) < 0.5)
            #expect(abs(row.selectSize.height - plainRow.selectSize.height) < 0.5)
        }
    }

    /// Reads the offscreen row's height and the embedded native menu's displayed choice and geometry.
    private static func measure<Content: View>(
        _ content: Content, in appearance: DesignAppearance
    ) throws -> (height: CGFloat, items: [String], selected: String?, selectSize: CGSize) {
        let host = IncreaseContrastAndPrefsRowTests.host(content, in: appearance)
        defer { host.window.close() }
        let buttons = IncreaseContrastAndPrefsRowTests.descendants(of: host.view).compactMap { $0 as? PrefsSelectButton }
        try #require(buttons.count == 1)
        let select = try #require(buttons.first)
        return (host.view.bounds.height, select.itemTitles, select.titleOfSelectedItem, select.bounds.size)
    }
}
