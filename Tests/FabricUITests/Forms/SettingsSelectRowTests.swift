import AppKit
import FabricTestViews
import SwiftUI
import Testing

@testable import FabricUI

/// Geometry of the Settings rows that place the same select under different titles.
@MainActor
struct SettingsSelectRowTests {
    @Test func repeatedTitlesKeepTheirOwnSelectionAndDoNotShiftFollowingAccounts() throws {
        let items = ["Work", "Work", "Home"]
        var selected = 2
        let row = PrefsPopUpRow("Account", items: items, selection: Binding(get: { selected }, set: { selected = $0 }))
        let host = IncreaseContrastAndPrefsRowTests.host(row, in: .light)
        defer { host.window.close() }
        let button = try #require(TestViews.descendants(of: host.view).compactMap { $0 as? PrefsSelectButton }.first)
        let menu = try #require(button.menu)

        try #require(button.itemTitles == items)
        #expect(button.titleOfSelectedItem == "Home")
        for index in items.indices {
            menu.performActionForItem(at: index)
            #expect(selected == index)
        }
    }

    @Test func aLongDeviceNameKeepsTheEntireSelectorInsideTheSettingsColumn() throws {
        let name = "Conference room camera overlooking the entrance and the presentation screen"
        let row = PrefsPopUpRow(label: "Camera", items: [name], selection: .constant(0), help: nil).deviceSelect()

        for width: CGFloat in [358, PreferencesRows.measure] {
            let shown = try Self.measure(row.frame(width: width), in: .light)
            #expect(shown.selectSize.width == width)
            #expect(shown.selected == name)
        }
    }

    /// The section supplies its own title. A missing field label, a repeated section title, or help that occupies
    /// no room fails the row-height checks. Both rows must continue to host the native select.
    @Test(arguments: DesignAppearance.allCases)
    func fieldAndSectionSelectsReserveOnlyTheTextTheyDisplay(appearance: DesignAppearance) throws {
        let label = "Camera"
        let items = ["Automatic", "Desk"]
        let help = "Choose a camera for calls."
        let field = PrefsPopUpRow(label, items: items, selection: .constant(1), help: help)
        let section = SectionPopUpRow(label: label, items: items, selection: .constant(1), help: help)
        let plainSection = SectionPopUpRow(label: label, items: items, selection: .constant(1), help: nil)

        let fieldRow = try Self.measure(field, in: appearance)
        let sectionRow = try Self.measure(section, in: appearance)
        let plainRow = try Self.measure(plainSection, in: appearance)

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
        let buttons = TestViews.descendants(of: host.view).compactMap { $0 as? PrefsSelectButton }
        try #require(buttons.count == 1)
        let select = try #require(buttons.first)
        return (host.view.bounds.height, select.itemTitles, select.titleOfSelectedItem, select.alignmentRect(forFrame: select.frame).size)
    }
}
