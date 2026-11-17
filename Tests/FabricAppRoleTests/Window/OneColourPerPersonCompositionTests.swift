import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// One person, one picture, in every place the window draws them (the owner's report of 2026-11-17: a conversation with
/// someone who had left the company was the room's letter in one colour in the sidebar and the person's figure in
/// another in the conversation). Alice left both conversations; her messages stay. In each, the sidebar's row, the
/// header, the room intro and her message draw her default avatar from her user ID alone:
///
/// - room 0 has no name or picture of its own and is not marked direct (another app made it): it is her conversation;
/// - room 1 is marked direct (`m.direct`) and she is no longer in it: it is still hers.
///
/// A named room she left stays a room: its row draws the room's monogram.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OneColourPerPersonCompositionTests {
    /// Alice's member event once she left.
    static let aliceLeft = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
    /// Alice's member event once she left, naming her photo.
    static let aliceLeftWithPhoto = SceneState(
        type: "m.room.member", content: #"{"membership":"leave","avatar_url":"\#(photo)"}"#, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
    /// Alice's photo.
    static let photo = "mxc:" + "//fabric.test/alice-photo"
    /// A room name taken away: the room has no name of its own.
    static let noName = SceneState(type: "m.room.name", content: "{}")

    /// Everything the window draws of Alice in `room`, once the room shows.
    struct Drawn: Equatable {
        /// The sidebar row's avatar.
        var row: AvatarContent?
        /// The header's kind.
        var header: HeaderKind?
        /// The room intro's person.
        var introPerson: UserId?
        /// The avatar of her message's row.
        var message: AvatarContent?
    }

    /// What the window draws for `room` of `open`.
    static func drawn(_ room: RoomId, in open: OpenWindow) async throws -> Drawn {
        try await open.showRoomWithRows(room)
        let window = open.window
        await open.scene.settle {
            if case .known? = window.timeline.model?.intro?.state { true } else { false }
        }
        var drawn = Drawn()
        let list = open.session.list
        if let index = list.row(of: room) {
            drawn.row = (list.table.rowView(atRow: index, makeIfNecessary: true) as? RoomListRowView)?.avatarContent
        }
        drawn.header = window.header.content?.kind
        if case .known(let intro)? = window.timeline.model?.intro?.state {
            drawn.introPerson = intro.person
        }
        let timeline = window.timeline
        if let index = timeline.displayed.firstIndex(where: { row in
            if case .item(.event) = row.id { true } else { false }
        }) {
            drawn.message = (timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)?.avatarContent
        }
        return drawn
    }

    /// Room 0 (no name, not marked direct) and room 1 (marked direct), Alice gone from both: every place draws her.
    @Test func aPersonWhoLeftIsTheSamePictureEverywhere() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 1, state: [0: [Self.noName, Self.aliceLeft], 1: [Self.aliceLeft], 2: [Self.aliceLeft]]) {
            scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        let alice = AvatarContent.defaultAvatar(userID: AppScene.alice)

        // Act
        let unnamed = try await Self.drawn(open.rooms[0], in: open)
        let direct = try await Self.drawn(open.rooms[1], in: open)
        let named = try await Self.drawn(open.rooms[2], in: open)
        await open.close()

        // Assert
        for (name, drawn) in [("the unnamed conversation", unnamed), ("the direct conversation", direct)] {
            #expect(drawn.row == alice, "\(name)'s sidebar row draws \(String(describing: drawn.row))")
            #expect(drawn.header == .person(alice), "\(name)'s header draws \(String(describing: drawn.header))")
            #expect(drawn.introPerson == AppScene.alice, "\(name)'s intro names \(String(describing: drawn.introPerson))")
            #expect(drawn.message == alice, "\(name)'s message from Alice draws \(String(describing: drawn.message))")
        }
        #expect(named.row == .roomMonogram(roomID: open.rooms[2].rawValue, name: "Room 2"), "\(String(describing: named.row))")
        #expect(named.message == alice)
    }

    /// Search reads the conversation as the sidebar does, with the person's photo: a direct conversation whose person
    /// left (room 1), an unnamed one-to-one not marked direct (room 0) and a direct conversation of three (room 3, Alice
    /// and Carol) each carry the mark the sidebar's row draws; room 0 carries the photo Alice's member event names.
    @Test func searchReadsTheConversationAsTheSidebarDoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4, crowdedIn: [3], state: [0: [Self.noName, Self.aliceLeftWithPhoto], 1: [Self.aliceLeft]]) { scene, account in
            try await scene.syncGlobalAccountData(
                type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test","!room3:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        await open.scene.settle { open.window.search != nil && open.session.list.displayed.count >= 4 }
        let describer = try #require(open.window.search?.describer)
        let rooms = [open.rooms[0], open.rooms[1], open.rooms[3]]

        // Act
        let found = await describer.conversations(of: rooms)
        let marks = rooms.map { room in found.first { $0.room == room }?.mark }
        let faces = rooms.map { room in open.session.list.displayed.first { $0.id == room }?.face }
        let photo = found.first { $0.room == open.rooms[0] }?.photo
        await open.close()

        // Assert
        #expect(marks == [.person(AppScene.alice), .person(AppScene.alice), .group(AppScene.alice)], "\(marks)")
        #expect(faces == [.person(AppScene.alice), .person(AppScene.alice), .group(lead: AppScene.alice, others: 2)], "\(faces)")
        #expect(photo?.rawValue == Self.photo)
    }
}
