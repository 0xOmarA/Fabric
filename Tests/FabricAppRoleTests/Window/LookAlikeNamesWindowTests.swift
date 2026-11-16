import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Look-alike names in the composed window (hostile-input A8) over a table of hostile names: in a room where Alice and
/// impostors whose names look like hers all write, every one of their messages' sender lines carries the sender's
/// user ID, and so does every one of them in the member list, which draws no invisible or directional character; and a
/// direct chat with an impostor of a colleague is listed with the impostor's user ID.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LookAlikeNamesWindowTests {
    /// The impostors: each name looks like "Alice", with what the window must draw of it.
    static let impostors: [(user: String, name: String, drawn: String)] = [
        ("@zwsp:evil.test", "Alice\u{200B}", "Alice"),
        ("@cyrillic:evil.test", "\u{0410}lice", "\u{0410}lice"),
        ("@override:evil.test", "\u{202E}Alice", "Alice"),
        ("@joiner:evil.test", "Al\u{2060}ice", "Alice"),
        ("@capital:evil.test", "AIice", "AIice"),
    ]

    /// Alice and every impostor send one message to Room 0: each sender line reads the name with the user ID, and the
    /// member list names each of them so, with nothing invisible drawn.
    @Test func everyLookAlikeSenderShowsTheirUserID() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let users = try Self.impostors.map { try UserId($0.user) }
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Room 0", others: users)], in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: room, of: account.key)
            for (index, impostor) in Self.impostors.enumerated() {
                try await scene.name(users[index], impostor.name, in: room, of: account.key)
            }
            var messages = [SceneMessage.text("$alice:fabric.test", in: room, body: "from alice", at: 1_700_000_500_000)]
            for (index, user) in users.enumerated() {
                var message = SceneMessage.text("$m\(index):fabric.test", in: room, body: "from \(index)", at: 1_700_000_600_000 + Int64(index) * 60_000)
                message.sender = user
                messages.append(message)
            }
            try await scene.sync(messages, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.window.timeline.displayed.count >= Self.impostors.count + 1 }
        let timeline = open.window.timeline
        timeline.table.layoutSubtreeIfNeeded()

        // Act
        let events = ["$alice:fabric.test"] + Self.impostors.indices.map { "$m\($0):fabric.test" }
        let senderLines = try events.map { id in
            SearchNavigationTests.rowView(of: try EventId(id), in: timeline)?.drawnLines.first { $0.style == .sender }?.text
        }
        open.window.openConversationDetails(tab: .members)
        await open.scene.settle { open.window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == users[users.count - 1] } == true }
        let members: [DetailsMember] = open.window.details.feed?.shown?.groups.flatMap(\.members) ?? []
        let listed = members.map { ($0.id.rawValue, $0.name) }
        await open.close()

        // Assert
        let expected = ["Alice (@alice:fabric.test)"] + Self.impostors.map { "\($0.drawn) (\($0.user))" }
        #expect(senderLines == expected)
        for (user, shown) in zip(["@alice:fabric.test"] + Self.impostors.map(\.user), expected) {
            #expect(listed.first { $0.0 == user }?.1 == shown, "\(user): \(listed)")
        }
        #expect(listed.allSatisfy { $0.1.unicodeScalars.allSatisfy { !$0.properties.isBidiControl && !$0.properties.isDefaultIgnorableCodePoint } })
    }

    /// A direct chat with someone named like Alice, who shares Room 0 with the account: the chat's sidebar row reads the
    /// person's name with their user ID; a direct chat with someone whose name looks like nobody's reads the name alone.
    @Test func aDirectChatWithALookAlikeOfAColleagueIsListedWithTheirID() async throws {
        // Arrange
        let impostor = try UserId("@zwsp:evil.test")
        let stranger = try UserId("@zed:elsewhere.test")
        let posing = try RoomId("!posing:fabric.test")
        let plain = try RoomId("!plain:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice", in: try RoomId("!room0:fabric.test"), of: account.key)
            for (room, person) in [(posing, impostor), (plain, stranger)] {
                var unnamed = SceneState(type: "m.room.name", content: #"{"name":""}"#)
                unnamed.stateKey = ""
                var aliceLeft = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#)
                aliceLeft.stateKey = AppScene.alice.rawValue
                try await scene.join([SceneRoom(room: room, name: "", others: [person], state: [unnamed, aliceLeft])], in: account.key)
            }
            try await scene.name(impostor, "Alice\u{200B}", in: posing, of: account.key)
            try await scene.name(stranger, "Zed", in: plain, of: account.key)
            try await scene.syncGlobalAccountData(
                type: "m.direct", content: #"{"\#(impostor.rawValue)":["\#(posing.rawValue)"],"\#(stranger.rawValue)":["\#(plain.rawValue)"]}"#,
                in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        let title = { (room: RoomId) in
            list.displayed.first { $0.id == room }.map { Self.plain(RoomListText.title($0.title, locale: Locale(identifier: "en_US_POSIX"))) }
        }
        await open.scene.settle { title(posing) != nil && title(plain) != nil }

        // Act
        let titles = (title(posing), title(plain))
        await open.close()

        // Assert
        #expect(titles.0 == "Alice (@zwsp:evil.test)")
        #expect(titles.1 == "Zed")
    }

    /// `text` without the bidirectional isolates the strings put round names.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }
}
