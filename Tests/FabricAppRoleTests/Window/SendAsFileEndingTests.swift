@testable import FabricAppRole
import FabricCore
import FabricMedia
import FabricUI
import Testing

/// How a Send as File run ends (DESIGN 3.12.3, 3.11.8): only a file recorded, before or now, drops the message and keeps
/// the card's upload note; the three endings without a recorded file (not prepared, not recorded, its stored state
/// unreadable) each drop the note and tell the user why, so no note waits for a record that never comes.
struct SendAsFileEndingTests {
    /// Each ending says whether its file is recorded and what the user is told; a send's outcome maps to its ending.
    @Test func everyEndingWithoutARecordedFileDropsTheNoteAndSaysWhy() {
        // Arrange
        let endings: [SendAsFileEnding] = [.alreadyRecorded, .sent, .notPrepared(.tooLarge(limit: 4)), .notRecorded, .unreadable]

        // Act
        let recorded = endings.map(\.fileRecorded)
        let refusals = endings.map(\.refusal)
        let mapped = [MediaSendOutcome.sent, .notPrepared(.unreadable), .notRecorded(.localFault)].map(SendAsFileEnding.init)

        // Assert
        #expect(recorded == [true, true, false, false, false])
        #expect(refusals == [nil, nil, AppCopy.fileNotSent(.tooLarge(limit: 4)), AppCopy.fileNotRecorded, RoomAdminCopy.failure(.storage)])
        #expect(mapped == [.sent, .notPrepared(.unreadable), .notRecorded])
    }
}
