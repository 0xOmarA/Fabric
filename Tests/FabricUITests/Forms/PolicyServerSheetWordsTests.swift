import AppKit
import FabricStrings
import Testing

@testable import FabricUI

/// Set Policy Server says what its check is doing and found for every name typed (C-206): checking while it runs, what to
/// type for text that is no server name, that the room could not be read, and that the server could not be reached, never
/// silence or "doesn't offer a policy server" for any of these.
@MainActor
struct PolicyServerSheetWordsTests {
    /// Each answer of the check has its own words under the field, and only an offered key shows Use Server.
    @Test func everyCheckSaysWhatItFound() async {
        // Arrange
        let answers: [String: PolicyServerCheck] = [
            "not a name!": .notAServer, "members.example": .membersUnread, "far.example": .unreachable(server: "far.example"),
            "none.example": .notOffered(server: "none.example"),
        ]
        let sheet = PolicyServerSheet()
        sheet.check = { typed in answers[typed] ?? .waiting }
        _ = sheet.view
        var whileChecking: [String] = []
        var found: [String: [String]] = [:]
        var offersUse: [Bool] = []

        // Act
        for typed in answers.keys.sorted() {
            sheet.type(typed)
            whileChecking.append(sheet.resultWords.joined())
            await sheet.checked()
            found[typed] = sheet.resultWords
            offersUse.append(sheet.offersUse)
        }
        sheet.type("")
        let blank = sheet.resultWords

        // Assert
        #expect(whileChecking == answers.keys.sorted().map { L10n.roomAdminPolicyChecking(server: $0) }, "\(whileChecking)")
        #expect(found["not a name!"] == [L10n.roomAdminPolicyNotAServer()])
        #expect(found["members.example"] == [L10n.roomAdminPolicyMembersUnread()])
        #expect(found["far.example"] == [L10n.roomAdminPolicyUnreachable(server: "far.example")])
        #expect(found["none.example"] == [L10n.roomAdminPolicyNotOffered(server: "none.example")])
        #expect(offersUse.allSatisfy { !$0 })
        #expect(blank.isEmpty)
    }
}
