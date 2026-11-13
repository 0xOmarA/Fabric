import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Threads through the app as it ships (PLAN W15.2; trace row CAP-thread): Alice starts a thread from Bob's message,
/// and replies inside a thread to one of its messages; Bob's nio client and tuwunel hold each as an `m.thread` reply of
/// the root; the reverse, Bob's thread from nio, shows as the root's replies in Alice's conversation and its reply in the
/// thread card, never as a row of the conversation. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCapabilityTests {
    /// Alice takes Reply in Thread on Bob's message's row, which opens the thread card, types her reply there and
    /// presses Return: tuwunel holds her message as an `m.thread` reply of Bob's with the reply fallback to the root
    /// (`is_falling_back`, the thread's newest message), nio delivers it to Bob, the card shows it, and the conversation
    /// shows Bob's message as the root of one reply and no row of hers.
    @Test(arguments: HomeserverKind.allCases) func threadStartedFromTheRowReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await bob.sendText("Offsite agenda", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(root)) != nil }

            // Act
            try await app.perform(.replyInThread, on: root)
            try await app.settle("the thread card of Bob's message with its composer") {
                (try? app.window.threadCard.content?.root) == root && (try? app.window.threadCard.composer) != nil
            }
            try await app.sendInThread("Room booked")
            try await app.settle("Alice's thread reply placed in the card and counted on the root") {
                (try? app.shownThreadMessages().contains { $0.sender == alice.userID && $0.text == "Room booked" }) == true
                    && Self.replies(of: root, in: app) == .exact(1)
            }

            // Assert
            let reply = try #require(try app.shownThreadMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: room).messages(from: alice.userID)
            let relation = CapabilityRelation(type: "m.thread", event: root, inReplyTo: root, isFallingBack: true)
            #expect(atTuwunel.map(\.event) == [reply])
            #expect(atTuwunel.map(\.relation) == [relation])
            #expect(atTuwunel.map(\.body) == ["Room booked"])
            #expect(atNio.map(\.event) == [reply])
            #expect(atNio.map(\.relation) == [relation])
            #expect(try app.shownItem(reply) == nil)
        }
    }

    /// Bob starts a thread on his message from nio: Alice's conversation shows the message as the root of one reply and
    /// no row of the reply, and opening the thread from the root shows the reply in the card.
    @Test(arguments: HomeserverKind.allCases) func threadFromNioShowsItsRootsRepliesAndTheCard(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await bob.sendText("Offsite agenda", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(root)) != nil }

            // Act
            let reply = try await bob.replyInThread(of: root, latest: root, with: "Room booked", in: room)
            try await app.settle("Bob's thread counted on the root") { Self.replies(of: root, in: app) == .exact(1) }
            try await app.perform(.replyInThread, on: root)
            try await app.settle("Bob's reply in the thread card") { (try? app.shownThreadItem(reply)) != nil }

            // Assert
            #expect(try app.shownItem(reply) == nil)
            #expect(try app.shownThreadMessages().filter { $0.sender == bob.user }.map(\.event).contains(reply))
            #expect(try app.shownThreadMessages().first { $0.event == reply }?.text == "Room booked")
        }
    }

    /// Alice opens Bob's thread from its root and takes Reply on Bob's reply inside the card, types her answer and
    /// presses Return: tuwunel holds her message as an `m.thread` reply of the root whose `m.in_reply_to` names Bob's
    /// reply as a real reply (`is_falling_back` false, `threading.md` "Replies within threads"), nio delivers it to Bob,
    /// and the card shows it quoting Bob's reply.
    @Test(arguments: HomeserverKind.allCases) func threadReplyToAThreadMessageReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await bob.sendText("Offsite agenda", to: room)
            let bobsReply = try await bob.replyInThread(of: root, latest: root, with: "Who books the room?", in: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's thread counted on the root") { Self.replies(of: root, in: app) == .exact(1) }
            try await app.perform(.replyInThread, on: root)
            try await app.settle("Bob's reply in the thread card with its composer") {
                (try? app.shownThreadItem(bobsReply)) != nil && (try? app.window.threadCard.composer) != nil
            }

            // Act
            try await app.perform(.reply, on: bobsReply, in: .threadCard)
            try await app.sendInThread("I do")
            try await app.settle("Alice's answer placed in the card") {
                (try? app.shownThreadMessages().contains { $0.sender == alice.userID && $0.text == "I do" }) == true
            }

            // Assert
            let answer = try #require(try app.shownThreadMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: room).messages(from: alice.userID)
            let relation = CapabilityRelation(type: "m.thread", event: root, inReplyTo: bobsReply, isFallingBack: false)
            #expect(atTuwunel.map(\.event) == [answer])
            #expect(atTuwunel.map(\.relation) == [relation])
            #expect(atNio.map(\.event) == [answer])
            #expect(atNio.map(\.relation) == [relation])
            guard case .to(let quote) = try app.shownThreadItem(answer)?.content.reply else {
                Issue.record("Alice's answer quotes nothing in the card")
                return
            }
            #expect(quote.event == bobsReply)
            #expect(try app.shownItem(answer) == nil)
        }
    }

    /// In Bob's thread, Bob asks "Who books the room?", then "Which day?", then answers his first question from nio as a
    /// thread-aware client does: a real `m.in_reply_to` naming it, `is_falling_back` false. Alice opens the thread and the
    /// card shows his answer quoting the question it answers, not the thread's latest message; the conversation shows no
    /// row of it.
    @Test(arguments: HomeserverKind.allCases) func threadReplyFromNioQuotesItsMessageInTheCard(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await bob.sendText("Offsite agenda", to: room)
            let question = try await bob.replyInThread(of: root, latest: root, with: "Who books the room?", in: room)
            let latest = try await bob.replyInThread(of: root, latest: question, with: "Which day?", in: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's thread counted on the root") { Self.replies(of: root, in: app) == .exact(2) }

            // Act
            let answer = try await bob.replyInThread(of: root, answering: question, with: "I do", in: room)
            try await app.settle("Bob's answer counted on the root") { Self.replies(of: root, in: app) == .exact(3) }
            try await app.perform(.replyInThread, on: root)
            try await app.settle("Bob's answer in the thread card") { (try? app.shownThreadItem(answer)) != nil }

            // Assert
            guard case .to(let quote) = try app.shownThreadItem(answer)?.content.reply else {
                Issue.record("Bob's answer quotes nothing in the card")
                return
            }
            #expect(quote.event == question)
            #expect(quote.event != latest)
            #expect(try app.shownThreadMessages().first { $0.event == answer }?.text == "I do")
            #expect(try app.shownItem(answer) == nil)
        }
    }

    /// The replies the conversation's row of `root` counts; nil while it roots no thread or is not shown.
    static func replies(of root: EventId, in app: CapabilityApp) -> ThreadReplyCount? {
        guard case .message(let message) = try? app.shownItem(root)?.content, case .root(let replies, _) = message.header.thread else {
            return nil
        }
        return replies
    }
}
