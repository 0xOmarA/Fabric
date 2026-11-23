import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricWork
import Testing

/// `sync.fillHistory` through the production owner composition (DC 12.1, agent access 6.4, 2.5): the command an agent
/// submits at a stored gap goes to the account's inbox, and whichever process owns the account, the app or the agent,
/// imports it and fills the gap with its pagination controller.
///
/// The runtime runs on one manual time source that nothing advances, over a homeserver that answers the `/messages`
/// requests of an open timeline's page size (200, the fill's `visibleGap` demand) with one page reaching the room's
/// start and holds every other request unanswered: the ledger's own notification gap fill of the same gap asks for 100
/// and waits, so only the history fill can place the page, and every wait is for a commit.
@Suite(.serialized, .scratchDirectory)
struct FillHistoryRuntimeTests {
    /// The agent's command origin.
    static let origin = CommandOrigin.agentAccess(
        AgentAccessOrigin(
            client: try! ClientKey(bytes: Array(repeating: 2, count: 16)), tool: try! CommandTag("read_messages"),
            arguments: try! ArgumentDigest(bytes: Array(repeating: 3, count: 32))))

    /// A process of `role` owns an account whose room has a gap before its live end; the owner's composition registers
    /// the kind and its import (checked first, so a composition without them fails at once instead of waiting), and an
    /// agent's `sync.fillHistory` of that gap is imported and filled: the server answers exactly one page, the page's
    /// event is placed, the gap closes at the room's start and the intent is gone.
    @Test(arguments: [RuntimeRole.app, .agent])
    func fillHistoryRunsInWhicheverProcessOwns(role: RuntimeRole) async throws {
        // Arrange
        let time = ManualTimeSource()
        let history = try PagedHistory(room: try RoomId("!history:fabric.test"), owner: try UserId("@alice:fabric.test"))
        let server = PagedHistoryServer(page: history.page, answeredLimit: 200)
        let unit = try await RuntimeUnit.make(role: role, time: time.timeSource, sender: server)
        server.forward(to: unit.server)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        _ = await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        try await history.place(through: owner)
        let gap = try #require(try await history.gap(through: owner))
        let command = try Command(FillHistoryCommand(room: history.room, before: gap, limit: try HistoryFillLimit(30)), lane: .independent, origin: Self.origin)
        let registered = try await owner.composesHistoryFills()

        // Act
        if registered {
            _ = try await owner.submitter.submit(command)
            _ = await CommitWait.until(feed: owner.feed) { await Self.settled(IntentID(command.id), placing: history.paged, in: owner) }
        }
        let remaining = try await history.gap(through: owner)
        let placed = await Self.settled(IntentID(command.id), placing: history.paged, in: owner)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(registered)
        #expect(server.pages == 1)
        #expect(placed == .filled)
        #expect(remaining == nil)
    }

    /// Whether the fill `intent` ended: filled once its row is gone with `event` placed, failed when its row failed, and
    /// nil while it runs (or before it is imported).
    static func settled(_ intent: IntentID, placing event: EventId, in owner: AccountRuntime) async -> FillEnd? {
        try? await owner.readers.read { snapshot throws(StoreFailure) -> FillEnd? in
            switch try IntentRecords.header(of: intent, in: snapshot) {
            case .found(let header): return header.state == .failed ? .failed : nil
            case .noRow:
                guard case .interned = try snapshot.lookup(event) else {
                    return nil
                }
                return .filled
            }
        }.value ?? nil
    }
}

/// How a history fill ended.
enum FillEnd: Sendable, Equatable {
    /// Its row is gone and the page's event is placed.
    case filled
    /// Its row failed.
    case failed
}

extension AccountRuntime {
    /// Whether this owner's composition registers `sync.fillHistory`'s intent kind and the import of its command.
    func composesHistoryFills() throws -> Bool {
        let handler = owner.assembly.handlers.handler(for: InboxCommandKind(FillHistoryCommand.kind.rawValue), version: try PayloadVersion(1))
        return kinds.kind(FillHistoryKind.id) != nil && handler != nil
    }
}
