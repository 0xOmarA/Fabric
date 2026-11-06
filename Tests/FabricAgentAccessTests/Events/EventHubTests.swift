import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The event hub (agent access 8.3 to 8.5): kinds claim each arrival once, refining kinds first; the ignore list and the
/// grant view drop arrivals before any kind derives; a gap row is `messages_missing`; cursors are bound to the journal
/// epoch; a wait answers at once, at an arrival after the gather window, or at its deadline, all on the manual clock;
/// and the wait bounds answer `too_many_waits` at their edges.
@Suite(.scratchDirectory)
struct EventHubTests {
    /// The room.
    private static let room = AccessWorld.room
    /// Someone else.
    private static let bob = AccessWorld.bob

    /// The catalog of the probe kinds and the framework's `messages_missing`.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            ProbeMessage.self
            ProbeMention.self
            MessagesMissingEvent.self
        }
    }

    /// A wait of the test client on alice's first account for `kinds`.
    private static func wait(
        _ kinds: Set<EventKindName>, after: String? = nil, timeout: Duration = .zero, connection: Int = 1, client: ClientKey = AccessWorld.client,
        account: AccessGrant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
    ) -> EventWaitRequest {
        EventWaitRequest(client: client, connection: connection, accounts: [account], kinds: kinds, includeMyOwn: false, after: after, timeout: timeout)
    }

    /// AA-T17 `eventKindsClaimEachArrivalOnce`: a mention is claimed by `mention`, which refines `message`, and never
    /// also as a `message`; a plain message is a `message`; waiting for `message` returns both, each once, and the gap
    /// as `messages_missing`; waiting for `mention` returns the mention alone with the gap.
    @Test func eventKindsClaimEachArrivalOnce() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(Self.wait(["message"]))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob, flags: [.mentionsMe])
        journal.append(AccessWorld.aliceKey, source: .gap, type: "", room: Self.room)

        // Act
        let messages = try await hub.wait(Self.wait(["message"], after: start.cursor))
        let mentions = try await hub.wait(Self.wait(["mention"], after: start.cursor))

        // Assert
        #expect(messages.events.map(\.kind) == ["message", "mention", "messages_missing"])
        #expect(messages.events.map(\.seq) == [1, 2, 3])
        #expect(mentions.events.map(\.kind) == ["mention", "messages_missing"])
        #expect(messages.events.last?.payload == ["conversation": .string(Self.room.rawValue)])
    }

    /// AA-T8's event-kind legs (5.8): two kinds whose arrival filters overlap with no refinement are refused, whatever
    /// their order; disjoint discriminators, or a declared refinement, are accepted; a refinement of an unknown kind is
    /// refused.
    @Test func overlappingKindsNeedARefinement() throws {
        // Arrange
        let overlapping = { () throws(CatalogFailure) in
            _ = try AccessCatalog {
                ProbeMessage.self
                ProbeEdit.self
            }
        }
        let reversed = { () throws(CatalogFailure) in
            _ = try AccessCatalog {
                ProbeEdit.self
                ProbeMessage.self
            }
        }
        let unknownRefined = { () throws(CatalogFailure) in
            _ = try AccessCatalog { ProbeMention.self }
        }

        // Act
        let refined = try AccessCatalog {
            ProbeMessage.self
            ProbeRefinedEdit.self
        }
        let disjoint = try AccessCatalog {
            ProbePlain.self
            ProbeEdit.self
        }

        // Assert
        #expect(throws: CatalogFailure.eventKindsOverlap("message", "message_edited")) { try overlapping() }
        #expect(throws: CatalogFailure.eventKindsOverlap("message", "message_edited")) { try reversed() }
        #expect(throws: CatalogFailure.unknownEventKind("message")) { try unknownRefined() }
        #expect(refined.eventKinds.map(\.name) == ["message_edited", "message"])
        #expect(disjoint.eventKinds.count == 2)
    }

    /// The ignore list and the grant view apply before any kind derives (8.4, 4.10): an arrival from an ignored sender
    /// and one in a room the grant hides never reach a kind, and the cursor moves past them. The account is new to each
    /// run, so the process-wide derivation log holds only this run's derivations for it.
    @Test func ignoredArrivalsAndHiddenRoomsNeverReachAKind() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let ignored = MemoryIgnored()
        let visibility = MemoryVisibility()
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let grant = AccessWorld.grant(AccessWorld.alice, key: account, scope: .read)
        let hidden = try RoomId("!hidden:example.org")
        let carol = try UserId("@carol:example.org")
        ignored.set(account, [carol])
        visibility.hide(hidden)
        let hub = world.hub(try Self.catalog(), journal: journal, ignored: ignored, visibility: visibility)
        let start = try await hub.wait(Self.wait(["message"], account: grant))
        journal.append(account, source: .roomEvent, type: "m.room.message", room: Self.room, sender: carol)
        journal.append(account, source: .roomEvent, type: "m.room.message", room: hidden, sender: Self.bob)
        let shown = journal.append(account, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)

        // Act
        let result = try await hub.wait(Self.wait(["message"], after: start.cursor, account: grant))

        // Assert
        #expect(result.events.map(\.seq) == [shown.seq])
        #expect(DerivationLog.shared.derived(on: account) == [shown.seq])
    }

    /// The push routes read the ignore list too (8.6, 4.10): a push pass after an ignored sender's message and another
    /// person's message in another room reports only the other person's change.
    @Test func ignoredSendersNeverReachAPushPass() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let ignored = MemoryIgnored()
        let carol = try UserId("@carol:example.org")
        let elsewhere = try RoomId("!elsewhere:example.org")
        ignored.set(AccessWorld.aliceKey, [carol])
        let hub = world.hub(try Self.catalog(), journal: journal, ignored: ignored)
        await hub.startPushing([AccessWorld.aliceKey])
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: elsewhere, sender: carol)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)

        // Act
        let changes = await hub.pushPass(AccessWorld.aliceKey, user: AccessWorld.alice)

        // Assert
        #expect(changes.map(\.room) == [Self.room])
    }

    /// The user's own events are left out unless the filter asks for them, so an agent that replies does not wake itself.
    @Test func ownEventsNeedIncludeMyOwn() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(Self.wait(["message"]))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: AccessWorld.alice, flags: [.fromMe])
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)

        // Act
        let without = try await hub.wait(Self.wait(["message"], after: start.cursor))
        let with = try await hub.wait(
            EventWaitRequest(client: AccessWorld.client, connection: 1, accounts: [grant], kinds: ["message"], includeMyOwn: true, after: start.cursor, timeout: .zero))

        // Assert
        #expect(without.events.isEmpty)
        #expect(with.events.map(\.kind) == ["message"])
    }

    /// `wait_for_events` on the manual clock (8.5): pending events answer at once; with none, an arrival answers once
    /// the 50 ms coalescing and 150 ms gather windows pass, with the burst that came in between together; a quiet filter
    /// answers empty when the clock reaches the deadline, never before.
    @Test func waitAnswersAtOnceAtAnArrivalOrAtItsDeadline() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(Self.wait(["message"]))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        let atOnce = try await hub.wait(Self.wait(["message"], after: start.cursor, timeout: .seconds(50)))

        // Act
        let arrival = world.time.activity.root("test.wait") {
            await Self.attempt { () throws(ToolError) in try await hub.wait(Self.wait(["message"], after: atOnce.cursor, timeout: .seconds(50))) }
        }
        await world.time.advance(by: .zero)
        await world.time.advance(by: .seconds(1))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        await hub.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .zero)
        await world.time.advance(by: EventHub.coalescing)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        await world.time.advance(by: EventHub.gather)
        let burst = try await arrival.value.get()
        let quiet = world.time.activity.root("test.wait") {
            await Self.attempt { () throws(ToolError) in try await hub.wait(Self.wait(["mention"], after: burst.cursor, timeout: .seconds(50))) }
        }
        await world.time.advance(by: .zero)
        await world.time.advance(by: .milliseconds(49_999))
        let pendingBeforeDeadline = await hub.pendingCount
        await world.time.advance(by: .milliseconds(1))
        let deadline = try await quiet.value.get()

        // Assert
        #expect(atOnce.events.count == 1)
        #expect(burst.events.map(\.seq) == [2, 3])
        #expect(pendingBeforeDeadline == 1)
        #expect(deadline.events.isEmpty)
        #expect(await hub.pendingCount == 0)
    }

    /// Event cursors are bound to the journal epoch (4.8, 8.5): a cursor older than the oldest row continues from it and
    /// reports the skipped events; a journal restarted in a new epoch makes it `cursor_expired`; another client's or a
    /// tampered cursor is `cursor_invalid`.
    @Test func cursorsAreBoundToTheJournalEpoch() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(Self.wait(["message"]))
        for _ in 0..<5 {
            journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        }
        journal.prune(AccessWorld.aliceKey, below: 4)
        let other = try ClientKey(bytes: Array(repeating: 9, count: 16))

        // Act
        let skipped = try await hub.wait(Self.wait(["message"], after: start.cursor))
        let otherClient = await Self.failure { () throws(ToolError) in _ = try await hub.wait(Self.wait(["message"], after: skipped.cursor, client: other)) }
        let tampered = await Self.failure { () throws(ToolError) in _ = try await hub.wait(Self.wait(["message"], after: skipped.cursor + "A")) }
        journal.restart(AccessWorld.aliceKey, epoch: 2)
        let expired = await Self.failure { () throws(ToolError) in _ = try await hub.wait(Self.wait(["message"], after: skipped.cursor)) }

        // Assert
        #expect(skipped.events.map(\.seq) == [4, 5])
        #expect(skipped.skippedEvents == 3)
        #expect(otherClient?.code == "cursor_invalid")
        #expect(tampered?.code == "cursor_invalid")
        #expect(expired?.code == "cursor_expired")
        #expect(skipped.cursor.hasPrefix("e1."))
    }

    /// What `body` answers or throws.
    static func attempt<Value: Sendable>(_ body: () async throws(ToolError) -> Value) async -> Result<Value, ToolError> {
        do {
            return .success(try await body())
        } catch {
            return .failure(error)
        }
    }

    /// The tool error `body` throws, or `nil`.
    private static func failure(_ body: () async throws(ToolError) -> Void) async -> ToolError? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}
