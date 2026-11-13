import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rows of the rooms-and-messages map that had no test through the app as it ships: blocking a person, forgetting a
/// conversation, marking one unread, the unread count in the room list, formatted text and `/me`, each driven through
/// the window and checked at tuwunel or by Bob's nio client.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountStateCapabilityTests {
    /// Alice blocks Bob from his person page's ⋯ menu, confirming the question: tuwunel's `m.ignored_user_list` of her
    /// account names Bob.
    @Test func blockFromThePersonMenuReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let menu = try await app.personMenu(of: bob.user, offering: "Copy user ID")
            let block = try #require(menu.items.firstIndex { $0.title.hasPrefix("Block ") })
            await app.act { menu.performActionForItem(at: block) }
            try await app.settle("Bob in Alice's ignored users at tuwunel", untilAsync: {
                ((try? await Self.accountData("m.ignored_user_list", of: alice, through: app))?["ignored_users"] as? [String: Any])?[bob.user.rawValue] != nil
            })

            // Assert
            let ignored = try await Self.accountData("m.ignored_user_list", of: alice, through: app)
            #expect((ignored["ignored_users"] as? [String: Any]).map { Set($0.keys) } == [bob.user.rawValue])
            #expect(app.prompts.confirmations.last?.confirmTitle == "Block")
        }
    }

    /// Alice leaves the room, opens it from the list and takes Forget Conversation…: the app asks tuwunel to forget it,
    /// and tuwunel no longer lists it among her left rooms.
    @Test func forgetFromTheConversationMenuReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(room)
            try await app.leaveShownRoom()
            try await app.settle("the left room at tuwunel", untilAsync: { (try? await scenario.server.leftRooms(of: alice))?.contains(room.rawValue) == true })
            let window = try app.window
            await app.act { session.open(room, origin: .keyboard) }
            try await app.settle("the left room shown") {
                if session.shownRoom == room, case .held = window.conversation { true } else { false }
            }
            let mark = try await app.listener.logMark()

            // Act
            await app.act { window.perform(.forgetConversation) }
            try await app.settle("the room forgotten at tuwunel", untilAsync: { (try? await scenario.server.leftRooms(of: alice))?.contains(room.rawValue) == false })

            // Assert
            let forgets = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path.hasSuffix("/forget") }
            #expect(forgets.map(\.status) == [200])
            #expect(try await !scenario.server.leftRooms(of: alice).contains(room.rawValue))
        }
    }

    /// Alice reads Bob's message, then takes Mark as Unread: tuwunel holds her `m.marked_unread` for the room as unread;
    /// Mark as Read clears it.
    @Test func markAsUnreadReachesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            _ = try await bob.sendText("Lunch?", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.attend()
            let window = try app.window
            try await app.settle("the room read") { window.shownReadState == .read }

            // Act
            await app.act { window.perform(.markAsRead) }
            try await app.settle("marked unread at tuwunel", untilAsync: {
                (try? await Self.roomData("m.marked_unread", of: alice, in: room, through: app))?["unread"] as? Bool == true
            })
            let shownUnread = window.shownReadState
            await app.act { window.perform(.markAsRead) }
            try await app.settle("marked read at tuwunel", untilAsync: {
                (try? await Self.roomData("m.marked_unread", of: alice, in: room, through: app))?["unread"] as? Bool == false
            })

            // Assert
            #expect(shownUnread == .unread)
            #expect(window.shownReadState == .read)
        }
    }

    /// Bob sends two messages to a room Alice is not looking at: her room list's badge counts two, as tuwunel counts her
    /// notifications.
    @Test func unreadCountInTheRoomListMatchesTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let quiet = try await bob.createRoom(named: "Quiet", members: [alice])
            let busy = try await bob.createRoom(named: "Busy", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.open(quiet)

            // Act
            _ = try await bob.sendText("One", to: busy)
            _ = try await bob.sendText("Two", to: busy)
            try await app.settle("two unread in the list") {
                if case .notify(let count) = session.listModel.content.items.first(where: { $0.id == busy })?.badge { count.value == 2 } else { false }
            }

            // Assert
            #expect(try await scenario.server.served(busy, as: alice).notifications == 2)
        }
    }

    /// Alice types bold, italic and inline code in Markdown and presses Return: tuwunel holds the message with its HTML,
    /// and Bob's nio client reads the same.
    @Test func formattedTextFromTheComposerReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.send("**Ship** it _today_ with `make`")
            try await app.settle("Alice's message at tuwunel", untilAsync: {
                (try? await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID))?.isEmpty == false
            })

            // Assert
            let atTuwunel = try #require(try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID).last)
            let atNio = try #require(try await bob.messageEvents(in: room).messages(from: alice.userID).last)
            let html = try #require(atTuwunel.formattedBody)
            #expect(html.contains("<strong>Ship</strong>"), "\(html)")
            #expect(html.contains("<em>today</em>"), "\(html)")
            #expect(html.contains("<code>make</code>"), "\(html)")
            #expect(atTuwunel.body == "**Ship** it _today_ with `make`" || atTuwunel.body == "Ship it today with make", "\(atTuwunel.body ?? "")")
            #expect(atNio.formattedBody == atTuwunel.formattedBody)
        }
    }

    /// Alice sends `/me waves`: tuwunel holds an `m.emote` whose body is "waves", which Bob's nio client reads.
    @Test func emoteFromTheComposerReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.send("/me waves")
            try await app.settle("Alice's emote at tuwunel", untilAsync: {
                (try? await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID))?.isEmpty == false
            })

            // Assert
            let sent = try #require(try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID).last)
            let content = try await Self.content(of: sent.event, in: room, as: bob)
            let atNio = try await bob.messageEvents(in: room).messages(from: alice.userID)
            #expect(content["msgtype"] as? String == "m.emote")
            #expect(content["body"] as? String == "waves")
            #expect(atNio.map(\.event) == [sent.event])
        }
    }

    /// `type`'s account data of `account`, read from tuwunel as the account.
    static func accountData(_ type: String, of account: TestAccount, through app: CapabilityApp) async throws -> [String: Any] {
        try await read("/_matrix/client/v3/user/\(escaped(account.userID.rawValue))/account_data/\(type)", as: account, through: app)
    }

    /// `type`'s account data of `account` for `room`, read from tuwunel as the account.
    static func roomData(_ type: String, of account: TestAccount, in room: RoomId, through app: CapabilityApp) async throws -> [String: Any] {
        try await read(
            "/_matrix/client/v3/user/\(escaped(account.userID.rawValue))/rooms/\(escaped(room.rawValue))/account_data/\(type)", as: account, through: app)
    }

    /// One JSON object read from tuwunel as `account`, through the app's listener under a client name of its own.
    static func read(_ path: String, as account: TestAccount, through app: CapabilityApp) async throws -> [String: Any] {
        let http = HarnessHTTP(baseURL: app.listener.url, userAgent: "oracle")
        let answer = try await http.send(RawAdminRequest(method: .get, path: path), bearer: account.accessToken).requiring(status: 200..<300, path: path)
        return try #require(try JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
    }

    /// The content of `event` as Bob's nio client reads it.
    static func content(of event: EventId, in room: RoomId, as reader: CapabilityCounterpart) async throws -> [String: Any] {
        let path = "/_matrix/client/v3/rooms/\(escaped(room.rawValue))/event/\(escaped(event.rawValue))"
        let answer = try await reader.request(.get, path).requiring(path: path)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
        return try #require(object["content"] as? [String: Any])
    }

    /// `text` escaped as one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
