import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A room read must keep user identity, membership and visibility in scope.
@Suite(.scratchDirectory)
struct AgentReadModelTests {
    @Test func detailsUseOneAuthorizedRoomAndRejectAnEncryptionChange() async throws {
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let first = SendHarness.room
        let other = try RoomId("!other:example.org")
        try await harness.join(other, state: try Self.otherState(of: other))
        let scope = Self.scope(harness)
        let visible = VisibleRoom(resolvedByGrant: other)
        let firstRead = try await ConversationReader(scope: scope, room: VisibleRoom(resolvedByGrant: first)).details()
        let secondRead = try await ConversationReader(scope: scope, room: visible).details()
        let restricted = AccountReadScope(account: scope.account, readers: scope.readers, rooms: .unencryptedOnly)
        let hidden = try await ConversationReader(scope: restricted, room: visible).details()

        let a = try #require(firstRead)
        let b = try #require(secondRead)
        #expect(a.members.first { $0.user == UnreadFixture.alice }?.name == UserText("Alice"))
        #expect(b.members.first { $0.user == UnreadFixture.alice }?.name == UserText("Alice Elsewhere"))
        #expect(!a.encrypted && b.encrypted)
        #expect(b.version == .known(.known(.v10)))
        #expect(b.history == .known(.joined))
        #expect(hidden == nil)
    }

    /// The joined member count (agent access 15.3): a room whose complete member list holds two joined members counts
    /// two; once the server reports 500 joined members, more than the list holds, the list is partial and the count is
    /// the server's, not the two members loaded.
    @Test func joinedMemberCountIsTheServersForAPartialList() async throws {
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let room = SendHarness.room
        let facts = ConversationReader(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: room))
        let complete = try await facts.details()?.count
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

        let partial = try await facts.details()?.count

        #expect(complete == 2)
        #expect(partial == 500)
    }

    /// The facts repository reads a state event's content only from its own room (agent access 7.9, CR-W12-112): the
    /// second room holds the fixture state, so its repository reads that content; the first room's full state, which
    /// never had the type, proves it absent; and a room the store has never seen reads as not loaded, never as absent.
    @Test func roomFactsRepositoryReadsStateContentOfItsOwnRoom() async throws {
        let harness = try await SendHarness.make(binding: .bound)
        let first = SendHarness.room
        let second = try RoomId("!other:example.org")
        let fixture = try RoomEvents.state("app.fabric.fixture", "", #"{"marker":"fixture"}"#, id: "$fixture-other", in: second)
        try await harness.join(second, state: try Self.otherState(of: second) + [fixture])
        let type = try EventType("app.fabric.fixture")

        let own = try await ConversationReader(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: second)).stateContent(of: type, at: StateKey(""))
        let other = try await ConversationReader(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: first)).stateContent(of: type, at: StateKey(""))
        let unseen = try await ConversationReader(scope: Self.scope(harness), room: VisibleRoom(resolvedByGrant: try RoomId("!unseen:example.org")))
            .stateContent(of: type, at: StateKey(""))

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

    /// A store bound to the harness's user and device: the account's own facts name that user and that device.
    @Test func ownAccountFactsNameTheBoundUserAndDevice() async throws {
        let harness = try await SendHarness.make(binding: .bound)
        let facts = OwnAccountFacts(scope: Self.scope(harness))

        let identity = try await facts.identity()

        #expect(identity == .bound(user: SendHarness.me, device: try DeviceId("SENDDEVICE")))
    }

    /// A binding row whose user names no interned user, or whose device ID is empty, is a corrupt row naming the
    /// column, never an unbound store or another identity.
    @Test(arguments: BindingDefect.allCases)
    func ownAccountFactsRefuseADefectiveBindingRow(_ defect: BindingDefect) async throws {
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.write { txn throws(StoreFailure) in
            switch defect {
            case .danglingUser: try txn.execute(BindingFixtureEdit.danglingUser, NoBindings(), effect: .bookkeeping)
            case .emptyDevice: try txn.execute(BindingFixtureEdit.emptyDevice, NoBindings(), effect: .bookkeeping)
            }
        }
        let facts = OwnAccountFacts(scope: Self.scope(harness))

        let outcome: Result<BindingIdentity, StoreFailure>
        do {
            outcome = .success(try await facts.identity())
        } catch {
            outcome = .failure(error)
        }

        #expect(outcome == .failure(.corruptRow(RowLocation(module: BindingFixtureModule.id, column: defect.column, defect: .outOfRange))))
    }

    /// The read scope agent access builds over `harness`'s readers, showing every room.
    static func scope(_ harness: SendHarness) -> AccountReadScope {
        AccountReadScope(account: harness.schema.store.account, readers: harness.readers, rooms: .everyRoom)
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
}

/// A defect of the binding row the account's own facts read.
enum BindingDefect: String, CaseIterable, Sendable, RawValueTestArgument {
    /// `user_nid` names no `user_ref` row.
    case danglingUser
    /// `device_id` is empty, which no device ID is.
    case emptyDevice

    /// The column the corrupt row names.
    var column: String {
        switch self {
        case .danglingUser: "user_id"
        case .emptyDevice: "device_id"
        }
    }
}
