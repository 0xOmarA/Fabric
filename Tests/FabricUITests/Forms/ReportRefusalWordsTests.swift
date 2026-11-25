import FabricAPI
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// The report form's refusals (DESIGN 3.18): a target the server cannot find is named with the server, a different
/// sentence for a message, a conversation and a person, never the one anonymous line for all three (C-163).
struct ReportRefusalWordsTests {
    /// Each target's not-found refusal names it and the server; any other failure keeps the room forms' sentence.
    @Test func aMissingTargetIsNamedWithTheServer() throws {
        // Arrange
        let server = try ServerName("example.org")
        let missing = RoomAdminFailure.connection(.refused(.notFound))
        let forbidden = RoomAdminFailure.connection(.refused(.forbidden))
        let room = ReportSubject(target: .room(try RoomId("!plans:example.org")), server: server, name: "Plans")
        let person = ReportSubject(target: .user(try UserId("@field:example.org")), server: server, name: "Field Reviewer")
        let message = ReportSubject(target: .event(try RoomId("!plans:example.org"), try EventId("$event")), server: server)

        // Act
        let sentences = [room, person, message].map { $0.sentence(of: missing) }

        // Assert
        #expect(sentences[0].contains("“Plans”") && sentences[0].contains("example.org"), "\(sentences)")
        #expect(sentences[1].contains("Field Reviewer") && sentences[1].contains("example.org"), "\(sentences)")
        #expect(sentences[2].contains("message"), "\(sentences)")
        #expect(Set(sentences).count == 3)
        #expect(!sentences.contains(RoomAdminCopy.failure(missing)))
        #expect(room.sentence(of: forbidden) == RoomAdminCopy.failure(forbidden))
    }
}
