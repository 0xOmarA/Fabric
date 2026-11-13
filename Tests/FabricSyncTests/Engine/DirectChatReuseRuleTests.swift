import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Which room starting a direct chat with Bob reuses (`DirectChatChoices.choice`, the lookup New Message, Message, chat
/// links and the agent's message tool share), by the account's `m.direct` (spec "Direct Messaging": user ID to the rooms
/// that are direct chats with that user) and the room's members: one `/sync` per case, applied by the engine.
@Suite(.scratchDirectory)
struct DirectChatReuseRuleTests {
    /// A room `m.direct` lists under Bob, Bob its only other member: reused.
    @Test func chatListedUnderThePersonIsReused() async throws {
        // Arrange
        let local = try await Self.synced(joined: [Self.room(Self.first, others: [Self.bob])], direct: [Self.bob: [Self.first]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .joined(try RoomId(Self.first)))
    }

    /// A room `m.direct` lists only under Carol is Carol's chat even with Bob its only other member now: not Bob's.
    @Test func chatListedOnlyUnderSomeoneElseIsNotReused() async throws {
        // Arrange
        let local = try await Self.synced(joined: [Self.room(Self.first, others: [Self.bob])], direct: [Self.carol: [Self.first]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .none)
    }

    /// Bob left the chat: a message there would reach no one, so a new chat is made.
    @Test func chatThePersonLeftIsNotReused() async throws {
        // Arrange
        let local = try await Self.synced(joined: [Self.room(Self.first, others: [], left: [Self.bob])], direct: [Self.bob: [Self.first]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .none)
    }

    /// Carol joined the direct chat: it grew into a group and is no longer the chat with Bob alone.
    @Test func chatThatGrewIsNotReused() async throws {
        // Arrange
        let local = try await Self.synced(joined: [Self.room(Self.first, others: [Self.bob, Self.carol])], direct: [Self.bob: [Self.first]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .none)
    }

    /// The account left the newer of two chats with Bob: the older one it is still in is reused.
    @Test func chatTheAccountLeftIsSkippedForTheOneItIsIn() async throws {
        // Arrange
        let local = try await Self.synced(
            joined: [Self.room(Self.first, others: [Self.bob], at: 2_000)], left: [Self.leftRoom(Self.second, at: 9_000)],
            direct: [Self.bob: [Self.first, Self.second]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .joined(try RoomId(Self.first)))
    }

    /// Two chats qualify: the one with the newer activity is reused.
    @Test func newestOfTwoQualifyingChatsIsReused() async throws {
        // Arrange
        let local = try await Self.synced(
            joined: [Self.room(Self.first, others: [Self.bob], at: 2_000), Self.room(Self.second, others: [Self.bob], at: 9_000)],
            direct: [Self.bob: [Self.first, Self.second]])

        // Act
        let choice = try await Self.choice(in: local)

        // Assert
        #expect(choice == .joined(try RoomId(Self.second)))
    }

    /// The account.
    private static let me = LocalEngine.me.rawValue
    /// The other person.
    private static let bob = "@bob:example.org"
    /// A third person.
    private static let carol = "@carol:example.org"
    /// The older room.
    private static let first = "!first-dm:example.org"
    /// The newer room.
    private static let second = "!second-dm:example.org"

    /// Bob's chat as the shared lookup chooses it.
    private static func choice(in local: LocalEngine) async throws -> DirectChatChoice {
        let bob = try UserId(Self.bob)
        return try await local.read { snapshot throws(StoreFailure) in
            try DirectChatChoices.choice(with: bob, account: LocalEngine.me, rooms: .everyRoom, in: snapshot)
        }
    }

    /// A joined room created by the account, with its own join, `others` joined and `left` gone, and one message at `ts`.
    private static func room(_ id: String, others: [String], left: [String] = [], at ts: Int = 2_000) -> String {
        let tag = id.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        let joins = others.enumerated().map { index, user in
            SyntheticSync.state("$join_\(index)_\(tag)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let leaves = left.enumerated().map { index, user in
            SyntheticSync.state("$leave_\(index)_\(tag)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"leave"}"#)
        }
        let state = SyntheticSync.baseState(room: id, creator: me, encrypted: false) + [SyntheticSync.ownJoin(of: id, user: me)] + joins + leaves
        return SyntheticSync.room(id, state: state, timeline: [SyntheticSync.message("$hello_\(tag)", sender: me, body: "hello", ts: ts)])
    }

    /// A member of `rooms.leave`: a room with Bob the account left, its last message at `ts`.
    private static func leftRoom(_ id: String, at ts: Int) -> String {
        let tag = id.replacingOccurrences(of: "!", with: "").replacingOccurrences(of: ":", with: "_")
        let state =
            SyntheticSync.baseState(room: id, creator: me, encrypted: false) + [
                SyntheticSync.state("$bob_\(tag)", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#)
            ]
        let leave = SyntheticSync.state("$own_leave_\(tag)", type: "m.room.member", key: me, sender: me, content: #"{"membership":"leave"}"#)
        let message = SyntheticSync.message("$hello_\(tag)", sender: bob, body: "hello", ts: ts)
        return #""\#(id)":{"state":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(message),\#(leave)],"limited":false,"prev_batch":"p_\#(tag)"}}"#
    }

    /// An engine that applied one response: `joined` and `left` rooms and the account's `m.direct` of `direct`.
    private static func synced(joined: [String], left: [String] = [], direct: [String: [String]]) async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        let entries = direct.sorted { $0.key < $1.key }.map { user, rooms in #""\#(user)":[\#(rooms.map { #""\#($0)""# }.joined(separator: ","))]"# }
        let account = #"{"type":"m.direct","content":{\#(entries.joined(separator: ","))}}"#
        var body = String(decoding: SyntheticSync.response(nextBatch: "s1", joined: joined, accountData: [account]), as: UTF8.self)
        if !left.isEmpty {
            body = body.replacingOccurrences(of: #""rooms":{"join":"#, with: #""rooms":{"leave":{\#(left.joined(separator: ","))},"join":"#)
        }
        local.server.answer(since: nil, with: .body(Array(body.utf8)))
        try await local.apply(through: "s1")
        return local
    }
}
