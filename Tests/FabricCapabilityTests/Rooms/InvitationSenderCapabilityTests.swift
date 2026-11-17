import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who an invitation is from, at tuwunel (hostile-input A6): a second account takes a contact's display name and sends
/// a direct-chat invitation from a room named after them; the window names the invitation by the inviter, and its bar
/// gives the inviter's user ID, warns that this is not the person the account knows, and says they share no
/// conversation.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitationSenderCapabilityTests {
    /// Sam Taylor shares a room with the account; Mallory, named "Sam Taylor" too, invites it to a direct chat in a room
    /// named "Sam Taylor (direct)". The list titles the invitation "Invitation from Sam Taylor", its compact row ends with
    /// Mallory's ID, and the bar reads Mallory's ID, the warning naming Sam Taylor and the first-contact line, as VoiceOver does.
    @Test func aSecondAccountUnderAContactsNameIsShownByItsID() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let me = try await scenario.server.registerUser(prefix: "me")
            let sam = try await scenario.server.registerUser(prefix: "sam")
            let mallory = try await scenario.server.registerUser(prefix: "mallory")
            try await scenario.server.setDisplayName("Sam Taylor", of: sam)
            try await scenario.server.setDisplayName("Sam Taylor", of: mallory)
            _ = try await scenario.server.createRoom(as: sam, CapabilityRoomSetup(name: "Team", members: [me]))
            let room = try await scenario.server.createRoom(
                as: mallory, CapabilityRoomSetup(name: "Sam Taylor (direct)", invite: [me.userID], isDirect: true))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(me)

            // Act
            let bar = try await app.openInvite(room)
            try await app.settle("the warning on the invitation's bar") { bar.shown.invitation?.resembles != nil }
            let lines = bar.shown.line.components(separatedBy: "\n").map(Self.plain)
            let spoken = bar.line.accessibilityLabel().map(Self.plain)
            let title = try app.listTitle(of: room)
            let list = try app.session.list
            let row = list.row(of: room).flatMap { list.table.rowView(atRow: $0, makeIfNecessary: false) as? RoomListRowView }

            // Assert
            let id = mallory.userID.rawValue
            #expect(lines == ["Sam Taylor (\(id)) invited you", "This is not the Sam Taylor you know. Their ID is \(id).", "You have no conversations with this person."])
            #expect(spoken == lines.joined(separator: "\n"))
            #expect(title.map(Self.plain) == "Invitation from Sam Taylor")
            #expect(row?.suffixText == id)
        }
    }

    /// `text` without the bidirectional isolates the strings put round names.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }
}
