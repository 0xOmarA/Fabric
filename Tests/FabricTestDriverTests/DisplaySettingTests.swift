@testable import FabricTestDriver
import FabricTestChannel
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A previous run's display settings must still be recoverable from the machine-wide journal.
@MainActor
@Suite(.scratchDirectory)
struct DisplaySettingTests {
    /// The journal keeps the first value of each display setting and ignores later changes of the same setting, while
    /// each of the four settings, and a notification setting, is a setting of its own.
    @Test func journalKeepsTheFirstValueOfEachDisplaySetting() throws {
        let journal = SettingsJournal(file: try TestScratch.newFolder(named: "journal").appending(path: "settings-journal.jsonl"))
        let changes: [SettingValue] = [
            .display(setting: .reduceTransparency(.off)), .display(setting: .reduceTransparency(.on)), .display(setting: .increaseContrast(.off)),
            .display(setting: .glassTint(.between(0.4))), .display(setting: .glassTint(.tinted)), .display(setting: .sidebarIconSize(.medium)),
            .display(setting: .sidebarIconSize(.small)), .focus(state: .off),
        ]

        for change in changes {
            try journal.record(change)
        }
        let entries = try journal.entries()

        let expected: [SettingValue] = [
            .display(setting: .reduceTransparency(.off)), .display(setting: .increaseContrast(.off)), .display(setting: .glassTint(.between(0.4))),
            .display(setting: .sidebarIconSize(.medium)), .focus(state: .off),
        ]
        #expect(entries == expected)
    }
}
