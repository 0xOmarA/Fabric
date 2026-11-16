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

    /// AA-T17 over random arrivals: every arrival yields at most one event, of the most refined kind that claims it
    /// (`mention` before `message`, a gap as `messages_missing`, a membership change as `membership_changed`, a rename
    /// or an unknown member change as nothing); a filter for `message` returns its refinements. Adding a kind that refines
    /// `membership_changed` moves no arrival away from that kind's waiters (only the claimed changes' kind changes), and
    /// adding a disjoint kind leaves every existing kind's results unchanged while its own arrivals reach its own waiters.
    @Test func eventKindsClaimEachArrivalOnceOverRandomArrivals() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let base = try AccessCatalog {
            ProbeMessage.self
            ProbeMention.self
            ProbeMembership.self
            MessagesMissingEvent.self
        }
        let refined = try AccessCatalog {
            ProbeMessage.self
            ProbeMention.self
            ProbeMembership.self
            MessagesMissingEvent.self
            ProbeDirectMembership.self
        }
        let disjoint = try AccessCatalog {
            ProbeMessage.self
            ProbeMention.self
            ProbeMembership.self
            MessagesMissingEvent.self
            ProbeToDevice.self
        }
        let hubs = [world.hub(base, journal: journal), world.hub(refined, journal: journal), world.hub(disjoint, journal: journal)]
        var starts: [String] = []
        for hub in hubs {
            starts.append(try await hub.wait(Self.wait(["message"])).cursor)
        }
        var random = SplitMix(seed: 0x17)
        var expected: [Int64: EventKindName] = [:]
        var expectedRefined: [Int64: EventKindName] = [:]
        var toDevice: [Int64] = []
        for _ in 0..<320 {
            switch Int.random(in: 0..<4, using: &random) {
            case 0:
                let mentions = Bool.random(using: &random)
                let relation = EventRelation.allCases.randomElement(using: &random)
                let arrival = journal.append(
                    AccessWorld.aliceKey, source: Bool.random(using: &random) ? .roomEvent : .settle, type: "m.room.message", room: Self.room,
                    sender: Self.bob, flags: mentions ? [.mentionsMe] : [], facts: ArrivalFacts(relation: relation))
                expected[arrival.seq] = mentions ? "mention" : "message"
                expectedRefined[arrival.seq] = expected[arrival.seq]
            case 1:
                let change = Bool.random(using: &random) ? MemberChange.allCases.randomElement(using: &random) : nil
                let direct = Bool.random(using: &random)
                let arrival = journal.append(
                    AccessWorld.aliceKey, source: .roomEvent, type: "m.room.member", room: Self.room, sender: Self.bob, flags: direct ? [.direct] : [],
                    facts: ArrivalFacts(memberChange: change))
                if change == .membership {
                    expected[arrival.seq] = "membership_changed"
                    expectedRefined[arrival.seq] = direct ? "direct_membership_changed" : "membership_changed"
                }
            case 2:
                let arrival = journal.append(AccessWorld.aliceKey, source: .gap, type: "", room: Self.room)
                expected[arrival.seq] = "messages_missing"
                expectedRefined[arrival.seq] = "messages_missing"
            default:
                toDevice.append(journal.append(AccessWorld.aliceKey, source: .toDevice, type: "m.room_key_request", sender: Self.bob).seq)
            }
        }

        // Act
        var results: [[AccessEvent]] = []
        for (hub, start) in zip(hubs, starts) {
            results.append(try await Self.drain(hub, kinds: ["message", "membership_changed"], after: start))
        }
        let devices = try await Self.drain(hubs[2], kinds: ["device_message"], after: starts[2])

        // Assert
        let claimed = expected.keys.sorted()
        #expect(results[0].map(\.seq) == claimed)
        #expect(results[0].map(\.kind) == claimed.compactMap { expected[$0] })
        #expect(results[1].map(\.seq) == claimed)
        #expect(results[1].map(\.kind) == claimed.compactMap { expectedRefined[$0] })
        #expect(results[1].contains { $0.kind == "direct_membership_changed" })
        #expect(results[2].map(\.seq) == results[0].map(\.seq))
        #expect(results[2].map(\.kind) == results[0].map(\.kind))
        #expect(devices.map(\.seq) == toDevice)
    }

    /// Every `ArrivalDiscriminator` case has an evaluator (AA-T17, 8.3): a discriminator of each case matches an arrival
    /// whose facts satisfy it and refuses one whose facts do not or are unknown, and `.any` matches both. A new case
    /// needs a form, and this switch then needs its witness, so a case added without an evaluator fails here.
    @Test func everyArrivalDiscriminatorCaseHasAnEvaluator() throws {
        // Arrange
        let witnesses = ArrivalDiscriminatorForm.allCases.map { form in
            switch form {
            case .any:
                DiscriminatorWitness(
                    discriminator: .any, holding: ArrivalFacts(memberChange: .avatar), failing: nil)
            case .memberChange:
                DiscriminatorWitness(
                    discriminator: .memberChange([.displayName]), holding: ArrivalFacts(memberChange: .displayName),
                    failing: ArrivalFacts(memberChange: .membership))
            case .relation:
                DiscriminatorWitness(
                    discriminator: .relation([.replace]), holding: ArrivalFacts(relation: .replace), failing: ArrivalFacts(relation: .thread))
            case .msgtype:
                DiscriminatorWitness(
                    discriminator: .msgtype(["m.text"]), holding: ArrivalFacts(msgtype: "m.text"), failing: ArrivalFacts(msgtype: "m.image"))
            }
        }
        let arrival = { (facts: ArrivalFacts) in
            JournalArrival(
                account: AccessWorld.aliceKey, seq: 1, source: .roomEvent, type: "m.room.message", room: Self.room, event: nil, sender: Self.bob,
                flags: ArrivalFlags([]), facts: facts)
        }

        // Act
        let judged = witnesses.map { witness in
            let filter = ArrivalFilter(sources: [.roomEvent], types: [], discriminator: witness.discriminator)
            return JudgedWitness(
                form: witness.discriminator.form, holding: filter.matches(arrival(witness.holding)),
                failing: witness.failing.map { filter.matches(arrival($0)) }, unknown: filter.matches(arrival(.unknown)))
        }

        // Assert
        #expect(judged.map(\.form) == ArrivalDiscriminatorForm.allCases)
        for result in judged {
            #expect(result.holding, "\(result.form) refuses facts that satisfy it")
            #expect(result.failing != true, "\(result.form) matches facts that do not satisfy it")
            #expect(result.unknown == (result.form == .any), "\(result.form) judges unknown facts wrongly")
        }
    }

    /// `display_name_changed` folds (8.3, 4.10): one person's rename to one name in several conversations within one
    /// result is one event, in the place of the first, whose `conversations_affected` counts the conversations the grant
    /// can see; a rename to another name and another person's rename to the same name stay their own events.
    @Test func aRenameAcrossConversationsFoldsIntoOneEventCountingVisibleOnes() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let hidden = try RoomId("!hidden:example.org")
        let second = try RoomId("!second:example.org")
        let third = try RoomId("!third:example.org")
        let carol = try UserId("@carol:example.org")
        visibility.hide(hidden)
        let catalog = try AccessCatalog {
            ProbeRename.self
            MessagesMissingEvent.self
        }
        let hub = world.hub(catalog, journal: journal, visibility: visibility)
        let start = try await hub.wait(Self.wait(["display_name_changed"]))
        let renames: [RenameRow] = [
            RenameRow(room: Self.room, sender: Self.bob, name: 7), RenameRow(room: hidden, sender: Self.bob, name: 7),
            RenameRow(room: second, sender: carol, name: 7), RenameRow(room: second, sender: Self.bob, name: 7),
            RenameRow(room: third, sender: Self.bob, name: 8), RenameRow(room: third, sender: Self.bob, name: 7),
        ]
        var seqs: [Int64] = []
        for rename in renames {
            let event = try EventId("$\(UUID().uuidString):example.org")
            ProbeNames.shared.set(event, name: rename.name)
            seqs.append(
                journal.append(
                    AccessWorld.aliceKey, source: .roomEvent, type: "m.room.member", room: rename.room, event: event, sender: rename.sender,
                    facts: ArrivalFacts(memberChange: .displayName)
                ).seq)
        }

        // Act
        let result = try await hub.wait(Self.wait(["display_name_changed"], after: start.cursor))

        // Assert
        #expect(result.events.map(\.seq) == [seqs[0], seqs[2], seqs[4]])
        #expect(result.events.map(\.sender) == [Self.bob, carol, Self.bob])
        #expect(
            result.events.map(\.payload) == [
                ["person": .string(Self.bob.rawValue), "new_name": 7, "conversations_affected": 3],
                ["person": .string(carol.rawValue), "new_name": 7, "conversations_affected": 1],
                ["person": .string(Self.bob.rawValue), "new_name": 8, "conversations_affected": 1],
            ])
    }

    /// The ignore list is read at every pass (4.10): a sender's messages yield nothing while the account ignores them,
    /// and once they are removed from the list their next message is an event again.
    @Test func aSenderRemovedFromTheIgnoreListYieldsEventsAgain() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let ignored = MemoryIgnored()
        let carol = try UserId("@carol:example.org")
        ignored.set(AccessWorld.aliceKey, [carol])
        let hub = world.hub(try Self.catalog(), journal: journal, ignored: ignored)
        let start = try await hub.wait(Self.wait(["message"]))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: carol)
        let whileIgnored = try await hub.wait(Self.wait(["message"], after: start.cursor))
        ignored.set(AccessWorld.aliceKey, [])
        let after = journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: carol)

        // Act
        let unignored = try await hub.wait(Self.wait(["message"], after: whileIgnored.cursor))

        // Assert
        #expect(whileIgnored.events.isEmpty)
        #expect(unignored.events.map(\.seq) == [after.seq])
        #expect(unignored.events.map(\.sender) == [carol])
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

    /// Every event a read of the events resource returns changes that resource (9), whatever its kind touches: a push
    /// pass names the account's events URI first for bob's message and for a gap, whose kind touches nothing, and not
    /// for alice's own message, which that read leaves out.
    @Test func pushPassNamesTheEventsResourceForEveryEventButTheUsersOwn() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        await hub.startPushing([AccessWorld.aliceKey])
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        journal.append(AccessWorld.aliceKey, source: .gap, type: "", room: Self.room)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: AccessWorld.alice, flags: [.fromMe])
        let events = ResourceURI(canonical: "fabric://account/\(URITemplate.percentEncode(AccessWorld.alice.rawValue))/events")

        // Act
        let changes = await hub.pushPass(AccessWorld.aliceKey, user: AccessWorld.alice)

        // Assert
        #expect(changes.count == 3)
        #expect(changes.map { $0.touches.first == events } == [true, true, false])
        #expect(changes.map { $0.touches.filter { $0 == events }.count } == [1, 1, 0])
    }

    /// The journal cannot be read when a connection's feed starts pushing for the account (a busy store): the next push
    /// pass takes the position, and the message after it is pushed. Before, the account had no push position for the life
    /// of the connection and every later pass answered nothing.
    @Test(.timeLimit(.minutes(1)))
    func aPushPositionNotTakenAtTheStartIsTakenAtTheNextPass() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        journal.failStateReads(1)
        await hub.startPushing([AccessWorld.aliceKey])
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)

        // Act
        let first = await hub.pushPass(AccessWorld.aliceKey, user: AccessWorld.alice)
        let pushed = journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        let second = await hub.pushPass(AccessWorld.aliceKey, user: AccessWorld.alice)

        // Assert
        #expect(first.isEmpty)
        #expect(second.map(\.position.seq) == [pushed.seq])
    }

    /// A channel push's cursor resumes at the pushed event (8.7), also when the push routes started for the account
    /// before its journal was written: the push position takes the journal's epoch once it is, so a wait after the
    /// cursor of the second message returns that message alone, not the journal from its first row.
    @Test func aPushCursorTakenBeforeTheJournalWasWrittenResumesAtThePushedEvent() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        await hub.startPushing([AccessWorld.aliceKey])
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)

        // Act
        let changes = await hub.pushPass(AccessWorld.aliceKey, user: AccessWorld.alice)
        let second = try #require(changes.last)
        let cursor = try #require(await hub.pushCursor(for: AccessWorld.client, account: AccessWorld.aliceKey, before: second.position))
        let resumed = try await hub.wait(Self.wait(["message"], after: cursor))

        // Assert
        #expect(changes.count == 2)
        #expect(second.position.epoch != nil)
        #expect(resumed.events.map(\.seq) == [2])
        #expect(resumed.skippedEvents == 0)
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

    /// A wait that parked before its account's journal was written (an account granted a moment ago) returns the first
    /// rows once the journal is written, and the cursor it answers resumes after them in that journal: a wait after it
    /// returns nothing, never the same message again (8.5).
    @Test func aWaitParkedBeforeTheJournalWasWrittenResumesAfterWhatItReturned() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let hub = world.hub(try Self.catalog(), journal: journal)
        let start = try await hub.wait(Self.wait(["message"]))
        let parked = world.time.activity.root("test.wait") {
            await Self.attempt { () throws(ToolError) in try await hub.wait(Self.wait(["message"], after: start.cursor, timeout: .seconds(50))) }
        }
        await world.time.advance(by: .zero)
        let pendingBeforeTheJournal = await hub.pendingCount

        // Act
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: Self.room, sender: Self.bob)
        await hub.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .zero)
        await world.time.advance(by: EventHub.coalescing)
        await world.time.advance(by: EventHub.gather)
        let woken = try await parked.value.get()
        let again = try await hub.wait(Self.wait(["message"], after: woken.cursor))

        // Assert
        #expect(pendingBeforeTheJournal == 1)
        #expect(woken.events.map(\.seq) == [1])
        #expect(again.events.isEmpty)
        #expect(again.skippedEvents == 0)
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

    /// Every event of `kinds` after `after`, waiting at once until an answer is empty.
    private static func drain(_ hub: EventHub, kinds: Set<EventKindName>, after: String) async throws -> [AccessEvent] {
        var cursor = after
        var events: [AccessEvent] = []
        while true {
            let answer = try await hub.wait(Self.wait(kinds, after: cursor))
            guard !answer.events.isEmpty else {
                return events
            }
            events += answer.events
            cursor = answer.cursor
        }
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

/// A discriminator with facts that satisfy it and, but for `.any`, facts that do not.
private struct DiscriminatorWitness {
    /// The discriminator.
    let discriminator: ArrivalDiscriminator
    /// Facts it holds for.
    let holding: ArrivalFacts
    /// Facts it fails for, `nil` for `.any`.
    let failing: ArrivalFacts?
}

/// How a filter of one witness judged its arrivals.
private struct JudgedWitness {
    /// The discriminator's case.
    let form: ArrivalDiscriminatorForm
    /// Whether the satisfying facts matched.
    let holding: Bool
    /// Whether the other facts matched, `nil` for `.any`.
    let failing: Bool?
    /// Whether unknown facts matched.
    let unknown: Bool
}

/// One rename the fold test appends.
private struct RenameRow {
    /// The conversation.
    let room: RoomId
    /// Who renamed.
    let sender: UserId
    /// The new name's number.
    let name: Int64
}
