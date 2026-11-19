import AppKit
import CoreImage
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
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
    /// The first timeline render uses a sender's picture already held by the account window.
    @Test func aWindowThatAlreadyHoldsThePhotoDrawsItInTheTranscript() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let sender = try UserId("@tern:example.org")
        let uri = try MxcUri("mxc://example.org/tern")
        let event = try EventId("$meeting:example.org")
        let rect = CGRect(x: 0, y: 0, width: 12, height: 12)
        let photo = try #require(CIContext().createCGImage(CIImage(color: .cyan).cropped(to: rect), from: rect))
        let membership = SceneState(
            type: "m.room.member", content: #"{"membership":"join","avatar_url":"\#(uri.rawValue)"}"#,
            sender: sender, stateKey: sender.rawValue)
        let message = SceneMessage(
            room: room, id: event.rawValue, type: "m.room.message", content: #"{"msgtype":"m.text","body":"See you later"}"#,
            timestamp: 1_700_000_100_000, sender: sender)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message], state: [0: [membership]])
        open.session.keptPictures.keep(photo, for: uri)

        // Act
        try await open.showRoomWithRows(room)
        let timeline = open.window.timeline
        let index = timeline.displayed.firstIndex { $0.id == .item(.event(event)) }
        let shown = index.flatMap { timeline.table.rowView(atRow: $0, makeIfNecessary: true) as? TimelineRowView }?.avatarContent
        await open.close()

        // Assert
        #expect(shown == .photo(photo))
    }

    /// Alice's member event once she left.
    static let aliceLeft = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
    /// Alice's member event with her photo.
    static let joinedWithPhoto = #"{"membership":"join","displayname":"Alice","avatar_url":"\#(photo)"}"#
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

    /// Search reads the conversation as the sidebar does: a direct conversation whose person left (room 1), an unnamed
    /// one-to-one not marked direct (room 0) and a direct conversation of three (room 3, Alice and Carol) each carry the
    /// mark the sidebar's row draws.
    @Test func searchReadsTheConversationAsTheSidebarDoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4, crowdedIn: [3], state: [0: [Self.noName, Self.aliceLeft], 1: [Self.aliceLeft]]) { scene, account in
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
        await open.close()

        // Assert
        #expect(marks == [.person(AppScene.alice), .person(AppScene.alice), .group(AppScene.alice)], "\(marks)")
        #expect(faces == [.person(AppScene.alice), .person(AppScene.alice), .group(lead: AppScene.alice, others: 2)], "\(faces)")
    }

    /// Alice joined with her photo, spoke, then left with a member event that carries no picture, as a leave does. Her
    /// last picture is the one picture of her in that conversation, by the one picture rule
    /// (`RoomSummaryRead.memberAvatar`): the sidebar's row, the header's person, the intro, search and her message all
    /// name it.
    @Test func aPersonWhoLeftShowsTheirLastPictureEverywhere() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let history = [
            SceneMessage(room: room, id: "$alice-photo:fabric.test", type: "m.room.member", content: Self.joinedWithPhoto, timestamp: 1_700_000_050_000,
                stateKey: AppScene.alice.rawValue),
            SceneMessage.text("$alice-said:fabric.test", in: room, body: "see you", at: 1_700_000_060_000),
            SceneMessage(room: room, id: "$alice-left:fabric.test", type: "m.room.member", content: #"{"membership":"leave"}"#, timestamp: 1_700_000_070_000,
                stateKey: AppScene.alice.rawValue, unsigned: #"{"prev_content":\#(Self.joinedWithPhoto)}"#),
        ]
        let open = try await OpenWindow.launch(rooms: 1, extra: history, state: [0: [Self.aliceLeft]]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let window = open.window
        await open.scene.settle {
            if case .known? = window.timeline.model?.intro?.state { open.window.search != nil } else { false }
        }

        // Act
        let row = open.session.list.displayed.first { $0.id == room }?.personAvatar
        var intro: MxcUri?
        if case .known(let read)? = window.timeline.model?.intro?.state {
            intro = read.personAvatar
        }
        let message = window.timeline.displayed.compactMap { item -> MxcUri? in
            guard let header = TimelineRowHeader.header(of: item.content), header.sender == AppScene.alice else {
                return nil
            }
            return header.senderAvatar
        }.first
        let header = try await open.session.surface.readers.read { snapshot throws(StoreFailure) in
            try ConversationMenuReads.memberProfile(of: AppScene.alice, in: room, in: snapshot).avatar
        }.value
        let search = await open.window.search?.describer.conversations(of: [room]).first?.photo
        let resultsPage = try await SearchPageWindowTests.pagePicture(of: try EventId("$alice-said:fabric.test"), saying: "see you", in: room, open: open)
        await open.close()

        // Assert
        let photo = try MxcUri(Self.photo)
        #expect(row == photo, "the sidebar's row: \(String(describing: row))")
        #expect(header == photo, "the header: \(String(describing: header))")
        #expect(intro == photo, "the intro: \(String(describing: intro))")
        #expect(search == photo, "search: \(String(describing: search))")
        #expect(resultsPage == photo, "the results page's result: \(String(describing: resultsPage))")
        #expect(message == photo, "her message: \(String(describing: message))")
    }

    /// The profile card and the person page opened from a conversation Alice left show her as that conversation does
    /// (the lead's decision of 2026-11-18): her last picture and her last name, as her message shows them, not the
    /// generated picture of the leave that carries none, and the page keeps them after her profile answers.
    @Test func theCardAndThePageShowAPersonWhoLeftAsTheConversationDoes() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, extra: Self.aliceSpokeThenLeft(in: room), state: [0: [Self.aliceLeft]])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let window = open.window
        Self.answerAlicesProfile(in: open)

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300), in: room)
        await open.scene.settle { window.details.card != nil }
        let card = (name: window.details.card?.content.name, photo: window.statistics.profilePhotos.last)
        window.details.card?.press(.viewProfile)
        await open.scene.settle { window.details.panel?.content.name == "Alice" }
        await open.commandsSettled()
        let page = (name: window.details.panel?.content.name, photo: window.statistics.profilePhotos.last)
        await open.close()

        // Assert
        let photo = try MxcUri(Self.photo)
        #expect(card.name == "Alice")
        #expect(card.photo == photo, "the card asked \(String(describing: card.photo))")
        #expect(page.name == "Alice")
        #expect(page.photo == photo, "the page asked \(String(describing: page.photo))")
        #expect(!window.statistics.profilePhotos.contains(try MxcUri("mxc:" + "//fabric.test/alice-global")))
    }

    /// Her profile answers another name and picture than the ones she had in the conversation.
    static func answerAlicesProfile(in open: OpenWindow) {
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200,
            body: #"{"displayname":"Alice Global","avatar_url":"mxc://fabric.test/alice-global"}"#)
    }

    /// Alice joined with her photo, spoke, then left with a member event that carries no picture.
    static func aliceSpokeThenLeft(in room: RoomId) -> [SceneMessage] {
        [
            SceneMessage(room: room, id: "$alice-photo:fabric.test", type: "m.room.member", content: Self.joinedWithPhoto, timestamp: 1_700_000_050_000,
                stateKey: AppScene.alice.rawValue),
            SceneMessage.text("$alice-said:fabric.test", in: room, body: "see you", at: 1_700_000_060_000),
            SceneMessage(room: room, id: "$alice-left:fabric.test", type: "m.room.member", content: #"{"membership":"leave"}"#, timestamp: 1_700_000_070_000,
                stateKey: AppScene.alice.rawValue, unsigned: #"{"prev_content":\#(Self.joinedWithPhoto)}"#),
        ]
    }
}
