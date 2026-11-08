import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// How `wait_for_events` answers through the server (agent access 15.5, 4.6): `more_available` only when more events
/// were waiting, and a pending wait whose client's access is revoked ends with step 2's `client_not_approved`.
@Suite(.scratchDirectory)
struct WaitAnswerTests {
    /// A full answer of two messages with nothing more waiting is `events`; with a third message waiting after them, the
    /// same call is `more_available`.
    @Test func moreAvailableOnlyWhenMoreEventsWait() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try AccessCatalog.production()
        let journal = MemoryJournal()
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let grants = SwitchableGrants()
        grants.set(AccessWorld.approved([grant]))
        let server = world.server(catalog, grants: grants, facts: Self.facts, events: world.hub(catalog, journal: journal))
        let first = try AccessWorld.call("wait_for_events", #"{"timeout_seconds":0}"#)
        let start = try #require(await server.callTool(first, for: AccessWorld.peer()).value(at: "cursor"))
        for index in 1...2 {
            _ = journal.append(
                AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$m\(index)"), sender: AccessWorld.bob)
        }
        let arguments: JSONValue = ["timeout_seconds": 0, "max_events": 2, "after": start]
        let call = try AccessWorld.call("wait_for_events", String(decoding: arguments.encoded(), as: UTF8.self))

        // Act
        let exact = await server.callTool(call, for: AccessWorld.peer())
        _ = journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, event: try EventId("$m3"), sender: AccessWorld.bob)
        let overflowing = await server.callTool(call, for: AccessWorld.peer())
        await world.finish()

        // Assert
        #expect(exact.value(at: "outcome") == "events")
        #expect(Self.count(exact.value(at: "events")) == 2)
        #expect(overflowing.value(at: "outcome") == "more_available")
        #expect(Self.count(overflowing.value(at: "events")) == 2)
    }

    /// A wait pending when the user removes the client ends at the change of access with `client_not_approved` and the
    /// code of the request step 2 records for it, never with a scope error.
    @Test func revokedWaitEndsAsClientNotApproved() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try AccessCatalog.production()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let hub = world.hub(catalog, journal: journal, visibility: visibility)
        let grants = SwitchableGrants()
        grants.set(AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]))
        let server = world.server(catalog, grants: grants, facts: Self.facts, events: hub)
        let call = try AccessWorld.call("wait_for_events", #"{"timeout_seconds":50}"#)
        let pending = world.time.activity.root("test.wait") { await server.callTool(call, for: AccessWorld.measuredPeer()) }
        await world.time.settle()

        // Act
        grants.set(.notApproved(AccessWorld.measured().key))
        visibility.uncover(AccessWorld.aliceKey)
        await hub.accessChanged()
        await world.time.settle()
        let ended = await pending.value
        await world.finish()

        // Assert
        #expect(ended.errorCode == "client_not_approved")
        guard case .string(let code)? = ended.errorMember("request_code") else {
            Issue.record("no request code")
            return
        }
        #expect(RequestCode(code) != nil)
    }

    /// Alice's account offers every tool.
    static let facts = FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [:])

    /// The number of elements of an array value.
    static func count(_ value: JSONValue?) -> Int? {
        guard case .array(let elements)? = value else {
            return nil
        }
        return elements.count
    }
}
