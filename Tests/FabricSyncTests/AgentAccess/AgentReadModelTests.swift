import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access's read seam (agent access 6.0, 4.10; CR-W12-53 (6)): every room-scoped read repository of FabricSync
/// and FabricE2EE is `AgentRoomReadable`, built for one room the grant's resolver returned, and reads that room only.
@Suite(.scratchDirectory)
struct AgentReadModelTests {
    /// The room-scoped read repositories of FabricSync, kept beside `Sources/FabricSync/Repositories/Room/`.
    static let syncRoomRepositories: [any AgentRoomReadable.Type] = [
        RoomTimelineRepository.self, RoomFactsRepository.self, RoomSummaryRepository.self, RoomRelationsRepository.self,
    ]
    /// The room-scoped read repositories of FabricE2EE, kept beside `Sources/FabricE2EE/Repositories/Room/`.
    static let e2eeRoomRepositories: [any AgentRoomReadable.Type] = [RoomSharingRepository.self]

    /// Each target's room repositories folder declares exactly the types its list names, and the list's element type
    /// makes each of them `AgentRoomReadable`: a new room-scoped repository without the conformance, or one the list
    /// does not name, fails here.
    @Test func everyRoomScopedReadRepositoryIsAgentRoomReadable() throws {
        // Arrange
        let folders = [
            ("Sources/FabricSync/Repositories/Room", Self.syncRoomRepositories),
            ("Sources/FabricE2EE/Repositories/Room", Self.e2eeRoomRepositories),
        ]

        // Act
        let found = try folders.map { folder, _ in try Self.declaredTypes(in: Repository.root.appending(path: folder, directoryHint: .isDirectory)) }

        // Assert
        for ((folder, listed), declared) in zip(folders, found) {
            #expect(declared == Set(listed.map { String(describing: $0) }), "\(folder)")
        }
    }

    /// Two joined rooms, each with its own message and reaction and the second with a sharing override: each
    /// repository built for the first room reads the first room's timeline, membership, summary, relations and
    /// sharing settings, and an event of the second room reads as not in the room.
    @Test func roomRepositoriesReadOnlyTheirOwnRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        try await harness.join(second)
        try await Self.place(first, [UnreadEvent.message("$first"), UnreadEvent.reaction("$first-like", to: try EventId("$first"))], in: harness)
        try await Self.place(second, [UnreadEvent.message("$second"), UnreadEvent.reaction("$second-like", to: try EventId("$second"))], in: harness)
        try await harness.write { txn throws(StoreFailure) in try SharingPolicyStore.setOverride(.verifiedUsersOnly, room: second, in: &txn) }
        let scope = AccountReadScope(account: harness.schema.store.account, readers: harness.readers, migrations: .empty, rooms: .everyRoom)
        let visible = VisibleRoom(resolvedByGrant: first)
        let unjoined = VisibleRoom(resolvedByGrant: try RoomId("!never:example.org"))

        // Act
        let window = try await RoomTimelineRepository(scope: scope, room: visible).window(.latest(try WindowRows(20))).value
        let membership = try await RoomFactsRepository(scope: scope, room: visible).ownMembership()
        let elsewhere = try await RoomFactsRepository(scope: scope, room: unjoined).ownMembership()
        let summary = try await RoomSummaryRepository(scope: scope, room: visible).summary()
        let summaries = try await harness.read { snapshot throws(StoreFailure) in
            [try RoomSummaryRead.summary(of: first, in: snapshot), try RoomSummaryRead.summary(of: second, in: snapshot)]
        }
        let relations = RoomRelationsRepository(scope: scope, room: visible)
        let own = try await relations.reactions(on: try EventId("$first"))
        let other = try await relations.reactions(on: try EventId("$second"))
        let sharing = try await RoomSharingRepository(scope: scope, room: visible).settings()

        // Assert
        guard case .window(let rows) = window else {
            Issue.record("the first room's timeline had no window")
            return
        }
        let events = rows.items.compactMap { row -> EventId? in
            guard case .event(let event) = row.id else { return nil }
            return event
        }
        #expect(events.contains(try EventId("$first")))
        #expect(!events.contains(try EventId("$second")))
        #expect(membership == .known(.joined))
        #expect(elsewhere != .known(.joined))
        #expect(summary == summaries[0])
        #expect(summary != summaries[1])
        guard case .inRoom(let groups) = own else {
            Issue.record("the first room's message read as not in the room")
            return
        }
        #expect(groups.map(\.key) == ["+1"])
        #expect(other == .notInRoom)
        #expect(sharing.room == .inheritsAccount)
    }

    /// Two joined rooms whose every fact differs (version, encryption, history visibility, members and the user's power
    /// level): the facts repository built for the first room reads each of the first room's facts, equal to the first
    /// room's read through `RoomFacts` as the account's own user and unequal to the second room's.
    @Test func roomFactsRepositoryReadsEveryFactOfItsOwnRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        try await harness.join(second, state: try Self.otherState(of: second))
        let facts = RoomFacts(account: SendHarness.me)
        let direct = try await harness.read { snapshot throws(StoreFailure) in
            try [first, second].map { room throws(StoreFailure) in
                RoomFactsReading(
                    encryption: try facts.encryption(of: room, in: snapshot), historyVisibility: try facts.historyVisibility(of: room, in: snapshot),
                    version: try facts.roomVersion(of: room, in: snapshot), members: try facts.members(of: room, in: snapshot),
                    capabilities: try facts.capabilities(of: room, in: snapshot))
            }
        }
        let repository = RoomFactsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: first))

        // Act
        let read = RoomFactsReading(
            encryption: try await repository.encryption(), historyVisibility: try await repository.historyVisibility(),
            version: try await repository.roomVersion(), members: try await repository.members(), capabilities: try await repository.capabilities())

        // Assert
        #expect(read == direct[0])
        #expect(read.encryption != direct[1].encryption)
        #expect(read.historyVisibility != direct[1].historyVisibility)
        #expect(read.version != direct[1].version)
        #expect(read.members != direct[1].members)
        #expect(read.capabilities != direct[1].capabilities)
        #expect(read.capabilities.sendState(try EventType("m.room.name"), stateKey: "") != direct[1].capabilities.sendState(try EventType("m.room.name"), stateKey: ""))
    }

    /// The joined member count (agent access 15.3): a room whose complete member list holds two joined members counts
    /// two; once the server reports 500 joined members, more than the list holds, the list is partial and the count is
    /// the server's, not the two members loaded.
    @Test func joinedMemberCountIsTheServersForAPartialList() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let room = SendHarness.room
        let facts = RoomFactsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: room))
        let complete = try await facts.joinedMemberCount()
        let hints = ServerRoomHints(
            summary: RoomSummaryHints(heroes: .absent, joinedMemberCount: .present(500), invitedMemberCount: .absent), unread: .none, threadUnread: .absent)
        let delta = RoomDelta(
            room: room, section: .join, state: RoomEvents.after([]),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [], accountData: [],
            hints: hints)
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: SendHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                try ServerHintWrites.write(hints, room: room, in: &txn)
            }
        }

        // Act
        let partial = try await facts.joinedMemberCount()

        // Assert
        #expect(complete == 2)
        #expect(partial == 500)
    }

    /// The facts repository reads a state event's content only from its own room (agent access 7.9, CR-W12-112): the
    /// second room holds the fixture state, so its repository reads that content; the first room's full state, which
    /// never had the type, proves it absent; and a room the store has never seen reads as not loaded, never as absent.
    @Test func roomFactsRepositoryReadsStateContentOfItsOwnRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        let fixture = try RoomEvents.state("app.fabric.fixture", "", #"{"marker":"fixture"}"#, id: "$fixture-other", in: second)
        try await harness.join(second, state: try Self.otherState(of: second) + [fixture])
        let type = try EventType("app.fabric.fixture")

        // Act
        let own = try await RoomFactsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: second)).stateContent(of: type, at: StateKey(""))
        let other = try await RoomFactsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: first)).stateContent(of: type, at: StateKey(""))
        let unseen = try await RoomFactsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: try RoomId("!unseen:example.org")))
            .stateContent(of: type, at: StateKey(""))

        // Assert
        guard case .known(let content) = own else {
            Issue.record("the second room's fixture state read as \(own)")
            return
        }
        #expect(content == ["marker": "fixture"])
        guard case .confirmedAbsent = other else {
            Issue.record("the first room's absent type read as \(other)")
            return
        }
        guard case .unknown(.notYetLoaded) = unseen else {
            Issue.record("a room the store never saw read as \(unseen)")
            return
        }
    }

    /// Two joined rooms, each with a message, its edit and a thread reply, and Alice named differently in each: the
    /// relations repository built for the first room reads the first message's effective content (the edit) and thread
    /// summary (the reply), an event of the second room reads as not in the room, and the summary repository reads
    /// Alice's name in the first room, not the second.
    @Test func relationsAndMemberNamesReadOnlyTheirOwnRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        let alice = UnreadFixture.alice
        try await harness.join(second, state: try Self.otherState(of: second))
        for (room, prefix) in [(first, "$first"), (second, "$second")] {
            let root = try EventId(prefix)
            try await Self.place(room, [UnreadEvent.message(prefix), Self.edit("\(prefix)-edit", of: root), UnreadEvent.threadReply("\(prefix)-reply", root: root)], in: harness)
        }
        let names = try await harness.read { snapshot throws(StoreFailure) in
            [try RoomSummaryRead.memberName(of: alice, in: first, snapshot: snapshot), try RoomSummaryRead.memberName(of: alice, in: second, snapshot: snapshot)]
        }
        let relations = RoomRelationsRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: first))
        let summary = RoomSummaryRepository(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: first))

        // Act
        let content = try await relations.effectiveContent(of: try EventId("$first"))
        let otherContent = try await relations.effectiveContent(of: try EventId("$second"))
        let thread = try await relations.threadSummary(of: try EventId("$first"))
        let otherThread = try await relations.threadSummary(of: try EventId("$second"))
        let name = try await summary.memberName(of: alice)

        // Assert
        guard case .inRoom(.computed(let effective)) = content, case .inRoom(.summary(let replies)) = thread else {
            Issue.record("the first message read no effective content or thread summary: \(content), \(thread)")
            return
        }
        #expect(effective.edit == .edited(by: try EventId("$first-edit")))
        #expect(replies.latest == (try EventId("$first-reply")))
        #expect(otherContent == .notInRoom)
        #expect(otherThread == .notInRoom)
        #expect(name == .named(UserText("Alice")))
        #expect(names == [.named(UserText("Alice")), .named(UserText("Alice Elsewhere"))])
    }

    /// A store bound to the harness's user and device: the account's own facts name that user and that device.
    @Test func ownAccountFactsNameTheBoundUserAndDevice() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let facts = OwnAccountFacts(scope: Self.scope(harness))

        // Act
        let identity = try await facts.identity()

        // Assert
        #expect(identity == .bound(user: SendHarness.me, device: try DeviceId("SENDDEVICE")))
    }

    /// A binding row whose user names no interned user, or whose device ID is empty, is a corrupt row naming the
    /// column, never an unbound store or another identity.
    @Test(arguments: BindingDefect.allCases)
    func ownAccountFactsRefuseADefectiveBindingRow(_ defect: BindingDefect) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.write { txn throws(StoreFailure) in
            switch defect {
            case .danglingUser: try txn.execute(BindingFixtureEdit.danglingUser, NoBindings(), effect: .bookkeeping)
            case .emptyDevice: try txn.execute(BindingFixtureEdit.emptyDevice, NoBindings(), effect: .bookkeeping)
            }
        }
        let facts = OwnAccountFacts(scope: Self.scope(harness))

        // Act
        let outcome: Result<BindingIdentity, StoreFailure>
        do {
            outcome = .success(try await facts.identity())
        } catch {
            outcome = .failure(error)
        }

        // Assert
        #expect(outcome == .failure(.corruptRow(RowLocation(module: BindingFixtureModule.id, column: defect.column, defect: .outOfRange))))
    }

    /// The read scope agent access builds over `harness`'s readers, showing every room.
    static func scope(_ harness: SendHarness) -> AccountReadScope {
        AccountReadScope(account: harness.schema.store.account, readers: harness.readers, migrations: .empty, rooms: .everyRoom)
    }

    /// A complete snapshot of `room` that differs from `UnreadFixture.baseState` in every fact the facts repository reads:
    /// version 10, encrypted, history visible to joined members only, Bob a member, Alice named "Alice Elsewhere" and the
    /// user at power level 100.
    static func otherState(of room: RoomId) throws -> [Decoded<TimelineEvent>] {
        try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"10"}"#, id: "$create-other", in: room),
            RoomEvents.state("m.room.member", UnreadFixture.alice.rawValue, #"{"membership":"join","displayname":"Alice Elsewhere"}"#, id: "$alice-other", in: room),
            RoomEvents.state("m.room.member", UnreadFixture.bob.rawValue, #"{"membership":"join","displayname":"Bob"}"#, id: "$bob-other", in: room),
            RoomEvents.state("m.room.power_levels", "", #"{"users":{"@me:example.org":100}}"#, id: "$power-other", in: room),
            RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":"joined"}"#, id: "$visibility-other", in: room),
            RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-other", in: room),
            RoomEvents.state("m.room.member", SendHarness.me.rawValue, #"{"membership":"join","displayname":"Myself"}"#, id: "$me-other", in: room),
        ]
    }

    /// Alice's edit of her message `original`.
    static func edit(_ id: String, of original: EventId) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.text","body":"* fixed","m.new_content":{"msgtype":"m.text","body":"fixed"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(original.rawValue)"}}"#)
    }

    /// Merges `events` at `room`'s live end as one sync batch.
    static func place(_ room: RoomId, _ events: [UnreadEvent], in harness: SendHarness) async throws {
        let edges = try UnreadEdges.first()
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
            }
        }
    }

    /// The names of the top-level types the Swift files of `folder` declare.
    static func declaredTypes(in folder: URL) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let declaration = /^(?:package |internal |private |fileprivate )?(?:final )?(?:struct|enum|class|actor|protocol) ([A-Za-z0-9_]+)/.anchorsMatchLineEndings()
        var names: Set<String> = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: declaration) {
                names.insert(String(match.output.1))
            }
        }
        return names
    }
}

/// The facts one room's facts repository reads, compared as one value.
private struct RoomFactsReading: Equatable {
    /// The room's encryption.
    let encryption: RoomEncryption
    /// Its history visibility.
    let historyVisibility: Knowledge<HistoryVisibility>
    /// Its version.
    let version: Knowledge<RoomVersion>
    /// Its members.
    let members: MemberSet
    /// What the user may do in it.
    let capabilities: RoomCapabilities
}

/// A defect of the binding row the account's own facts read.
enum BindingDefect: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `user_nid` names no `user_ref` row.
    case danglingUser
    /// `device_id` is empty, which no device ID is.
    case emptyDevice

    /// The case's name.
    var testDescription: String { rawValue }

    /// The column the corrupt row names.
    var column: String {
        switch self {
        case .danglingUser: "user_id"
        case .emptyDevice: "device_id"
        }
    }
}
