import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// `fab1.a.sent` over a composed host's account store (agent access 2.7, 4.2): a message an approved client's call
/// sends through the gateway's command side (`SendNoticingOperations` over `ProcessOperationsSource`) posts one notice
/// naming the conversation as the store names it, once the server accepted the send and its commit woke the account,
/// and nothing while the send waits at the server.
@Suite(.scratchDirectory)
struct SentNoticeBackingTests {
    /// The client.
    private static let client = try! ClientKey(bytes: Array(repeating: 0xA1, count: 16))
    /// The origin of the client's call.
    private static let origin = CommandOrigin.agentAccess(
        AgentAccessOrigin(client: client, tool: try! CommandTag("send_message"), arguments: try! ArgumentDigest(bytes: Array(repeating: 1, count: 32))))

    /// The send posts nothing while its `PUT` waits at the server, and one notice naming "Lobby" by its nid once the
    /// server accepted it.
    @Test func agentMessageSendPostsOneNoticeOnceTheServerAcceptedIt() async throws {
        // Arrange
        let world = try await SourcesWorld.start(named: "sent-backing")
        let manual = try world.host.manual
        let quiescence = try #require(world.host.environment.quiescence)
        let relays = AccountChangeRelays()
        let source = ProcessOperationsSource(access: world.access, kinds: try AgentAccessKinds.table(), relays: relays)
        let notices = SentRecorder()
        let sent = SentNotices(time: manual.timeSource, sends: source, choices: NotifyAll(), notices: notices)
        let operations = try await SendNoticingOperations(base: source, sends: sent).operations(for: world.account)
        let room = try RoomId("!plain:fabric.test")
        let command = try Command(
            SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: JSONObject()),
            lane: .serial(.room(room)), origin: Self.origin)
        let relaying = manual.activity.root("test.relays") { await relays.run(access: world.access, activity: manual.activity) { _ in } }
        await sent.follow([world.account])
        guard case .readers(let readers) = await world.access.readers(for: world.account) else {
            Issue.record("the account's store could not be read")
            return
        }
        let nid = try await readers.read { snapshot throws(StoreFailure) -> RoomNid? in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            return nid
        }.value

        // Act
        _ = try await operations.submit(command)
        try await quiescence.settle(untilExchanges: nil)
        let whileSending = notices.posted
        let accepted = world.host.server.answer(
            RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/%21plain%3Afabric.test/send/m.room.message/"), with: .ok(["event_id": "$sent-1"]))
        try await quiescence.settle(untilExchanges: nil)
        let afterSend = notices.posted
        await sent.stop()
        relaying.cancel()
        await relaying.value
        await world.stop()

        // Assert
        let roomNid = try #require(nid)
        #expect(whileSending.isEmpty)
        #expect(accepted != nil)
        #expect(
            afterSend == [
                .sent(AccessSentNotice(account: world.account, client: Self.client, clientName: "Claude Code", room: roomNid, roomName: UserText("Lobby")))
            ])
    }
}

/// Every send noticed under the name "Claude Code".
private struct NotifyAll: SendNoticeChoices {
    /// Notify.
    func choice(of client: ClientKey, on account: AccountKey) async -> SendNoticeChoice {
        .notify("Claude Code")
    }
}

/// The notices posted, in order.
private final class SentRecorder: AgentAccessNotices {
    /// The notices.
    private let notices = Mutex<[AgentAccessNotice]>([])

    /// Records `notice`.
    func post(_ notice: AgentAccessNotice) async {
        notices.withLock { $0.append(notice) }
    }

    /// The notices posted.
    var posted: [AgentAccessNotice] {
        notices.withLock { $0 }
    }
}
