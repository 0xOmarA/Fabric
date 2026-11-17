import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A verification asked for in the direct chat the person saw (`VerificationTarget.userInChat`): the request goes into
/// that chat or nowhere, and no chat is ever created for it, so a chat that went between Verify's look and the request
/// never leads to a chat and an invitation nobody agreed to. A plain `user` target, which the person agreed may start a
/// chat, still creates one.
@Suite(.scratchDirectory)
struct VerificationChatOnlyTests {
    /// A room that is not the account's direct chat with Alice.
    static let elsewhere = try! RoomId("!elsewhere:example.org")

    /// The chat the person saw is still Alice's direct chat: the request is queued there.
    @Test func aRequestInTheChatThePersonSawIsQueuedThere() async throws {
        // Arrange
        let bench = try await VerificationBench.make()

        // Act
        let started = try await bench.write { service, txn throws(StoreFailure) in
            try service.start(.userInChat(VerificationBench.alice, VerificationBench.room), in: &txn)
        }
        let sends = try await bench.roomSends()

        // Assert
        #expect(started == .requestedInRoom)
        #expect(sends.map(\.type) == ["m.room.message"])
    }

    /// The chat the person saw is not (or no longer) the direct chat: the start is refused, nothing is queued, and no
    /// chat is created; for Bob, with whom there is no chat at all, the same holds, while a plain `user` start for Bob
    /// creates the chat it was agreed to.
    @Test func aRequestWhoseChatIsGoneCreatesNothing() async throws {
        // Arrange
        let bench = try await VerificationBench.make()

        // Act
        let gone = try await bench.write { service, txn throws(StoreFailure) in
            try service.start(.userInChat(VerificationBench.alice, Self.elsewhere), in: &txn)
        }
        let noChat = try await bench.write { service, txn throws(StoreFailure) in
            try service.start(.userInChat(VerificationBench.bob, VerificationBench.room), in: &txn)
        }
        let sendsAfterRefusals = try await bench.roomSends()
        let createdAfterRefusals = try await bench.intents(ofKind: OpenDMKind.id)
        _ = try await bench.write { service, txn throws(StoreFailure) in try service.start(.user(VerificationBench.bob), in: &txn) }
        let createdWhenAgreed = try await bench.intents(ofKind: OpenDMKind.id)

        // Assert
        #expect(gone == .refused(.inRoomUnavailable))
        #expect(noChat == .refused(.inRoomUnavailable))
        #expect(sendsAfterRefusals.isEmpty)
        #expect(createdAfterRefusals.isEmpty)
        #expect(createdWhenAgreed.count == 1)
    }

    /// The command carries the chat: it reads back as written, and its payload is version 2, which a build knowing only
    /// version 1 holds rather than reading it as a plain `user` start.
    @Test func theCommandCarriesTheChatAtVersionTwo() throws {
        // Arrange
        let command = VerificationCommand.start(.userInChat(VerificationBench.alice, VerificationBench.room))

        // Act
        let read = try VerificationCommand(json: try JSONDocument.parse(command.jsonValue().encoded()).root)

        // Assert
        #expect(read == command)
        #expect(VerificationCommand.payloadVersions == DeclaredPayloadVersions(oldestReadable: 1, current: 2))
    }
}
