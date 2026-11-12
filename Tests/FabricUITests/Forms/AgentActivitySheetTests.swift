import FabricUI
import Foundation
import Testing

/// What VoiceOver reads for the activity sheet's rows (AA 11; DESIGN.md 3.24.13): each row is one element whose label
/// names every column with its heading, in the table's order, and the reset row reads its sentence.
@Suite
struct AgentActivitySheetTests {
    /// A row reads Time, App, Action, Account, Conversation and Result with their headings; a row recorded without a
    /// time says so; the reset row reads its sentence alone.
    @Test func voiceOverReadsEachRowWithItsHeadings() throws {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let send = AgentActivityEntry(
            id: 9, at: nil, app: "Claude Code", account: "@ava:example.org", action: "Send a message", conversation: "Plans", result: "Done")
        let timed = AgentActivityEntry(
            id: 8, at: Date(timeIntervalSince1970: 1_767_000_000), app: "Claude Code", account: "@ava:example.org", action: "Read messages",
            conversation: "Plans", result: "Done 3 times")

        // Act
        let spokenSend = AgentActivityCopy.spoken(send, locale: locale)
        let spokenTimed = AgentActivityCopy.spoken(timed, locale: locale)
        let spokenReset = AgentActivityCopy.spoken(.reset(id: 1), locale: locale)
        let at = try #require(timed.at)

        // Assert
        #expect(spokenSend == "Time: Time not known, App: Claude Code, Action: Send a message, Account: @ava:example.org, Conversation: Plans, Result: Done")
        #expect(spokenTimed.hasPrefix("Time: \(AgentsCopy.time(at, locale: locale)), App: Claude Code, Action: Read messages"))
        #expect(spokenTimed.hasSuffix("Result: Done 3 times"))
        #expect(spokenReset == AgentActivityCopy.historyReset)
    }
}
