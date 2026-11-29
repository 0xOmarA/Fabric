import AppKit
import FabricCore
import FabricTestTime
@testable import FabricUI
import Testing

/// LEAD-6: Report Message asks why, with four choices above the optional words (C-161), and the sheet the window shows
/// draws them, read as VoiceOver reads it (`HostedReport`). A room's report asks for words alone. Mistake: the sheet
/// stops showing the choices, though the model still offers them, or a room's report shows them too.
@MainActor
@Suite(.serialized)
struct ReportReasonChoicesShowTests {
    /// A message's report shows the question and its four reasons beside Report; a room's shows none of them.
    @Test func aMessageReportShowsItsFourReasonsAndARoomReportNone() async throws {
        // Arrange
        let reasons = [RoomCopy.reportReasonSpam, RoomCopy.reportReasonAbuse, RoomCopy.reportReasonHarmful, RoomCopy.reportReasonOther]
        let time = ManualTimeSource().timeSource
        let gateways = ScriptedRoomGateways(ScriptedRoomGateways.Script())
        let message = ReportModel(
            target: .event(ReportCancelIsTrueTests.room, try EventId("$spam:example.org")), reporter: gateways, time: time)
        let room = ReportModel(target: .room(ReportCancelIsTrueTests.room), reporter: gateways, time: time)

        // Act
        let messageSheet = await ReportCancelIsTrueTests.sheet(message)
        let messageReading = await messageSheet.read(showing: RoomCopy.reportReasonOther)
        messageSheet.close()
        let roomSheet = await ReportCancelIsTrueTests.sheet(room)
        let roomReading = await roomSheet.read(showing: RoomCopy.reportButton)
        roomSheet.close()

        // Assert
        #expect(message.reasonChoices == reasons)
        for reason in reasons {
            #expect(messageReading.words.contains(reason), "\(reason) on the message's sheet: \(messageReading.words)")
        }
        #expect(messageReading.words.contains(RoomCopy.reportReasonQuestion))
        #expect(messageReading.buttons.contains(RoomCopy.reportButton))
        #expect(roomReading.buttons.contains(RoomCopy.reportButton))
        #expect(reasons.allSatisfy { !roomReading.words.contains($0) }, "\(roomReading.words)")
    }
}
