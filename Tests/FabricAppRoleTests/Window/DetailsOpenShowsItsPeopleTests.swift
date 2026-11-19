import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Opening a conversation's details on the Members tab, as the header's facepile does, frame by frame in the production
/// window (the owner, 18 November: "the app seems to be full of these flickers"): from the first moment the sheet
/// exists it lists the conversation's people, and no member's row is made again or configured again in any later frame
/// until the window comes to rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsOpenShowsItsPeopleTests {
    /// Room 0 with Alice and Carol: every event and frame from the open to rest is looked at. The sheet never lists
    /// nobody, ends listing the three of them, and each member's row keeps its first view and configuration.
    @Test func membersTabOpensListingItsPeopleAndDrawsNoRowAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: [0])
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let carol = try UserId("@carol:fabric.test")
        var findings: [String] = []
        var rowsSeen: [UserId: (view: ObjectIdentifier, configurations: Int)] = [:]
        var looks = 0
        var listed: Set<UserId> = []

        // Act
        window.openConversationDetails(tab: .members)
        _ = await open.scene.settleEnding {
            guard let sheet = window.details.sheet else {
                return false
            }
            looks += 1
            listed = Set(Self.people(in: sheet.members))
            if listed.isEmpty {
                findings.append("look \(looks): the Members tab lists nobody")
            }
            for (user, cell) in Self.cells(in: sheet.members) {
                let now = (view: ObjectIdentifier(cell), configurations: cell.configurationCount)
                if let seen = rowsSeen[user], seen != now {
                    findings.append("look \(looks): \(user)'s row was drawn again (\(seen) then \(now))")
                }
                rowsSeen[user] = now
            }
            return false
        }
        await open.close()

        // Assert
        #expect(looks > 0)
        #expect(listed == [AppScene.me, AppScene.alice, carol])
        #expect(findings.isEmpty, "\(findings)")
    }

    /// The people the Members tab lists, in order.
    static func people(in members: DetailsMembersView) -> [UserId] {
        members.rows.compactMap { row in
            guard case .member(let member) = row else {
                return nil
            }
            return member.id
        }
    }

    /// The member cells the table holds now, by person.
    static func cells(in members: DetailsMembersView) -> [(UserId, DetailsMemberCell)] {
        var found: [(UserId, DetailsMemberCell)] = []
        members.table.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? DetailsMemberCell {
                found.append((cell.member.id, cell))
            }
        }
        return found
    }
}
