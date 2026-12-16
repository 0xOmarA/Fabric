@testable import FabricTestDriver
import FabricTestChannel
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The display settings the glass checks switch (DESIGN.md 2.9.11, 4.2 R15; CR-W14-56): journaled once per setting
/// with the value found first, so `restoreAll` puts each back to what the owner had, and written on the wire as the
/// suite's copy of the protocol reads them.
@MainActor
@Suite(.scratchDirectory)
struct DisplaySettingTests {
    /// The journal keeps the first value of each display setting and ignores later changes of the same setting, while
    /// each of the four settings, and a notification setting, is a setting of its own.
    @Test func journalKeepsTheFirstValueOfEachDisplaySetting() throws {
        // Arrange
        let journal = SettingsJournal(file: try TestScratch.newFolder(named: "journal").appending(path: "settings-journal.jsonl"))
        let changes: [SettingValue] = [
            .display(setting: .reduceTransparency(.off)), .display(setting: .reduceTransparency(.on)), .display(setting: .increaseContrast(.off)),
            .display(setting: .glassTint(.between(0.4))), .display(setting: .glassTint(.tinted)), .display(setting: .sidebarIconSize(.medium)),
            .display(setting: .sidebarIconSize(.small)), .focus(state: .off),
        ]

        // Act
        for change in changes {
            try journal.record(change)
        }
        let entries = try journal.entries()

        // Assert
        let expected: [SettingValue] = [
            .display(setting: .reduceTransparency(.off)), .display(setting: .increaseContrast(.off)), .display(setting: .glassTint(.between(0.4))),
            .display(setting: .sidebarIconSize(.medium)), .focus(state: .off),
        ]
        #expect(entries == expected)
    }

    /// A display-setting request decodes from the JSON line the suite writes, and its change answer encodes the
    /// previous and current values under the setting's own keys.
    @Test func displaySettingRequestsAndAnswersKeepTheirWireForm() throws {
        // Arrange
        let line = #"{"id":"g1","timeoutMilliseconds":40000,"command":{"setDisplaySetting":{"setting":{"glassTint":{"_0":{"tinted":{}}}}}}}"#
        let change = DriverResult.changed(
            change: SettingChange(previous: .display(setting: .sidebarIconSize(.medium)), current: .display(setting: .sidebarIconSize(.large))))

        // Act
        let request = try JSONDecoder().decode(DriverRequest.self, from: Data(line.utf8))
        let encoded = String(decoding: try JSONEncoder().encode(DriverResponse(id: "s1", result: change)), as: UTF8.self)

        // Assert
        #expect(request.command == .setDisplaySetting(setting: .glassTint(.tinted)))
        #expect(encoded.contains(#""previous":{"display":{"setting":{"sidebarIconSize":{"_0":"Medium"}}}}"#), "\(encoded)")
        #expect(encoded.contains(#""current":{"display":{"setting":{"sidebarIconSize":{"_0":"Large"}}}}"#), "\(encoded)")
    }
}
