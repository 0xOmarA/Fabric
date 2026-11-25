import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// "Conversations in <space>" (the owner's report of 2026-11-24): every conversation is named and pictured as the
/// sidebar names and pictures it, never by its room ID; every row is the same height with one line under the name,
/// however long a conversation's description is or whatever link it holds.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SpaceListNamesAndRowsTests {
    /// The space.
    static let space = "!space:fabric.test"
    /// A description of three lines with a long link, as the owner's had.
    static let longTopic = "Weekly planning for the whole team.\nNotes live at https://docs.example.org/a/very/long/path/that/goes/on/and/on/to/the/notes/page?with=query&and=more\nAsk in the thread before posting."

    /// The space's hierarchy: Room 0 named, Room 1 and Room 2 direct messages with no name, Room 3 left by Alice with no
    /// name, the long-described room, an unjoined room with only an address, and an unjoined room with neither.
    static func hierarchy() -> String {
        let topic = longTopic.replacingOccurrences(of: "\n", with: "\\n")
        func room(_ id: String, _ extra: String = "", members: Int = 2) -> String {
            #"{"room_id":"\#(id)",\#(extra)"num_joined_members":\#(members),"world_readable":false,"guest_can_join":false,"join_rule":"public","children_state":[]}"#
        }
        let rooms = [
            #"{"room_id":"!space:fabric.test","name":"Work","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"}"#,
            room("!room0:fabric.test", #""name":"Room 0","#),
            room("!room1:fabric.test"), room("!room2:fabric.test"), room("!room3:fabric.test", members: 1),
            room("!long:fabric.test", #""name":"Planning","topic":"\#(topic)","#, members: 45),
            room("!aliased:fabric.test", ##""canonical_alias":"#lobby:fabric.test","##, members: 3),
            room("!bare:fabric.test", members: 4),
        ]
        return #"{"rooms":[\#(rooms.joined(separator: ","))]}"#
    }

    /// The window with the space's list open, and the list's rows once they are drawn.
    static func openList() async throws -> (OpenWindow, SpaceBrowserPageController) {
        let noName = SceneState(type: "m.room.name", content: "{}")
        let aliceLeft = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
        let open = try await OpenWindow.launch(rooms: 4, space: "Work", spaceChildren: [0, 1, 2, 3], state: [1: [noName], 2: [noName], 3: [noName, aliceLeft]]) {
            scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test","!room2:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200, body: hierarchy())
        open.session.show(try RoomId(space), anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)
        let form = await RoomFormsCompositionTests.form(in: open, pressing: { _ in info.explore(nil) })
        guard case .spaceExplorer(let model) = form else {
            throw ListMissing.notShown
        }
        await open.scene.settle { model.state.activity == .idle && model.state.children.count == 7 }
        let page = try #require(open.window.form?.window.contentViewController as? SpaceBrowserPageController)
        page.view.layoutSubtreeIfNeeded()
        return (open, page)
    }

    /// The list did not open.
    enum ListMissing: Error {
        /// No space list.
        case notShown
    }

    /// No row is named by a room ID: joined conversations by the sidebar's name, an unjoined one by its address without
    /// "#" and server, else "Unnamed conversation".
    @Test func everyRowIsNamedAsTheSidebarNamesIt() async throws {
        // Arrange
        let (open, page) = try await Self.openList()
        await open.scene.settle { open.session.list.displayed.count >= 4 }

        // Act
        let names = page.roomRows.map { $0.title }
        let sidebar = [1, 2, 3].map { index in open.session.list.displayed.first { $0.id == open.rooms[index] }.map { RoomListText.title($0.title, locale: .current) } }
        let byRoom = Dictionary(zip(page.roomRows.map { $0.room }, names), uniquingKeysWith: { first, _ in first })
        await open.close()

        // Assert
        #expect(!names.contains { $0.hasPrefix("!") }, "\(names)")
        #expect([1, 2, 3].map { byRoom[open.rooms[$0].rawValue] } == sidebar, "\(names) against \(sidebar)")
        #expect(byRoom["!aliased:fabric.test"] == "lobby")
        #expect(byRoom["!bare:fabric.test"] == L10n.roomTitleUnnamed())
    }

    /// Every row is as tall as the others with its name at the same inset, and the line under the name is one line,
    /// cut at the row's end with an ellipsis: the long description's lines and link never wrap or end mid-letter.
    @Test func everyRowIsOneHeightWithOneLineUnderTheName() async throws {
        // Arrange
        let (open, page) = try await Self.openList()

        // Act
        let heights = Set(page.roomRows.map { $0.frame.height })
        let insets = Set(page.roomRows.map { $0.titleInset })
        let lines = page.roomRows.map { $0.metaLineCount }
        let endings = page.roomRows.map { $0.metaLineEnding }
        let long = page.roomRows.first { $0.room == "!long:fabric.test" }
        await open.close()

        // Assert
        #expect(heights.count == 1, "\(heights)")
        #expect(insets.count == 1, "\(insets)")
        #expect(lines.allSatisfy { $0 == 1 }, "\(lines)")
        #expect(endings.allSatisfy { $0 == .byTruncatingTail }, "\(endings)")
        #expect(long?.toolTip?.contains("https://docs.example.org/a/very/long/path") == true)
    }

    /// The direct messages and the empty room are pictured as the sidebar pictures them: a person's conversation by its
    /// person with no join-rule glyph, never by a letter tile made from the room ID or under a "#".
    @Test func everyJoinedRowIsPicturedAsTheSidebarPicturesIt() async throws {
        // Arrange
        let (open, page) = try await Self.openList()
        await open.scene.settle { open.session.list.displayed.count >= 4 }
        let list = open.session.list
        list.table.layoutSubtreeIfNeeded()

        // Act
        let rooms = [1, 2, 3].map { open.rooms[$0] }
        let inTheList = rooms.map { room in page.roomRows.first { $0.room == room.rawValue }?.picture }
        let glyphs = rooms.map { room in page.roomRows.first { $0.room == room.rawValue }?.showsGlyph }
        let longGlyph = page.roomRows.first { $0.room == "!long:fabric.test" }?.showsGlyph
        let inTheSidebar = rooms.map { room in
            list.row(of: room).flatMap { (list.table.rowView(atRow: $0, makeIfNecessary: true) as? RoomListRowView)?.avatarContent }
        }
        await open.close()

        // Assert
        #expect(inTheList == inTheSidebar, "\(inTheList) against \(inTheSidebar)")
        #expect(inTheList.first == .defaultAvatar(userID: AppScene.alice))
        #expect(glyphs.first == false && glyphs[1] == false, "\(glyphs)")
        #expect(longGlyph == true)
    }
}
