import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The owner's second report on the real window ("sometimes it would match if a letter is there", 2026-11-16): the
/// suggestions panel's conversations for one typed letter (spec M17, M26; DESIGN 3.6.2; DC 14.6).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchSuggestionLetterTests {
    /// Three rooms "Room 0" to "Room 2", every one with Alice (`@alice:fabric.test`) and the account
    /// (`@me:fabric.test`), Carol in "Room 1": "r" offers all three and "1" only "Room 1", by their names; "a" (Alice's
    /// initial), "c" (Carol's) and "f" (the server in every member's user ID) offer none. Mistake caught: the
    /// directory's old rule, which matched any word of a room's name, address, topic, members' names and user IDs,
    /// so "f" offered every room on the server (as the owner's company server name would) and "a" every room Alice
    /// is in.
    @Test func oneLetterOffersOnlyConversationsWhoseNameBeginsWithIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, crowdedIn: [1])
        let field = open.window.searchField
        await open.scene.settle { open.session.listModel.content.items.count >= 3 }

        // Act
        var offered: [String: Set<RoomId>] = [:]
        for letter in ["r", "1", "a", "c", "f"] {
            SearchWindowTests.type(letter, into: field)
            await field.settled()
            offered[letter] = Self.conversations(in: field.content)
        }
        await open.close()

        // Assert
        #expect(offered["r"] == Set(open.rooms))
        #expect(offered["1"] == [open.rooms[1]])
        #expect(offered["a"] == [])
        #expect(offered["c"] == [])
        #expect(offered["f"] == [])
    }

    /// The conversations the typed panel lists.
    static func conversations(in content: SearchSuggestionsContent) -> Set<RoomId> {
        guard case .typing(let rows) = content else {
            return []
        }
        var rooms = Set<RoomId>()
        for row in rows {
            if case .conversation(let conversation) = row {
                rooms.insert(conversation.room)
            }
        }
        return rooms
    }
}
