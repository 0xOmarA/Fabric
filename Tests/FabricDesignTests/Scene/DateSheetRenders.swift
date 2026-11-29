import AppKit
import FabricAppRole
import FabricStrings
import FabricTestHarness
import FabricUI
import Foundation
import Testing

extension SettingsSheetRenders {
    /// The date sheets as the window shows them (C-169: Jump to Date's calendar had no render): Jump to date… with its
    /// month calendar on the latest day, which offers no later one, and Custom Range… with From and To side by side, To
    /// never before From, light and dark at a fixed day in UTC. Each reads its title, its line and its buttons, and the
    /// calendars hold the days they were given.
    @Test func dateSheetsRenderWithTheirCalendars() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "date-sheets")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let latest = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 12)))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 17)))
        var outputs: [(state: String, words: [String], expected: [String])] = []
        var jumpDays: [Date] = []
        var ranges: [ClosedRange<Date>] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            let jump = SheetPrompts.jumpToDateSheet(latest: latest, calendar: calendar)
            let range = SheetPrompts.customRangeSheet(initial: start...end, latest: latest, calendar: calendar)
            jumpDays.append(jump.picker.dateValue)
            ranges.append(range.chosen())
            let sheets: [(String, NSViewController, [String])] = [
                ("jump-to-date", jump.sheet, [L10n.jumpToDateTitle(), L10n.jumpToDateDetail(), L10n.jumpToDateConfirm(), AppCopy.cancel]),
                ("custom-range", range.sheet, [L10n.searchRangeTitle(), L10n.searchRangeDetail(), L10n.searchRangeConfirm(), L10n.searchRangeFrom(), L10n.searchRangeTo()]),
            ]
            for (state, sheet, expected) in sheets {
                let window = FormsRenderFixtures.sheetWindow(sheet)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                window.setContentSize(sheet.view.fittingSize)
                sheet.view.layoutSubtreeIfNeeded()
                let size = sheet.view.fittingSize
                let key = try RenderKey(
                    surface: "s24-sheets", state: state, appearance: appearance,
                    size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                outputs.append((state, RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }, expected))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == 4)
        for output in outputs {
            for word in output.expected {
                #expect(RenderedText.contains(word, in: output.words), "\(output.state): \(word) in \(output.words)")
            }
        }
        #expect(jumpDays.allSatisfy { calendar.isDate($0, inSameDayAs: latest) })
        #expect(ranges.allSatisfy { $0 == start...end })
    }
}
