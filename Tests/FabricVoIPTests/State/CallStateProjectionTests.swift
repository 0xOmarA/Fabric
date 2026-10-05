import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// `CallStateProjection` and `CallStateReader` over a real account store (ES 1.6.3, V2, V3, V11): records
/// are reduced from whatever reached the store, in event order, and PN's reader sees each change once in the
/// transaction that made it.
@Suite(.scratchDirectory) struct CallStateProjectionTests {
    /// The room every test uses.
    private let room = TestIDs.room("calls")

    /// Invites with `version` `"1"`, `1`, `0` (without `party_id`) and `"2"` each form one record in the
    /// transaction that stores them, normalised to the right protocol level, and storing them again changes
    /// nothing (V11).
    @Test func inviteVersionVariantsDecodeOnce() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob
        let invites = [
            StoredEvent(id: TestIDs.event("v1"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("c-string", party: "BOBPARTY", version: "1")),
            StoredEvent(id: TestIDs.event("v2"), type: "m.call.invite", sender: bob, timestamp: 1_001, content: CallContent.invite("c-number", party: "BOBPARTY", version: 1)),
            StoredEvent(id: TestIDs.event("v3"), type: "m.call.invite", sender: bob, timestamp: 1_002, content: CallContent.invite("c-legacy", party: nil, version: 0)),
            StoredEvent(id: TestIDs.event("v4"), type: "m.call.invite", sender: bob, timestamp: 1_003, content: CallContent.invite("c-future", party: "BOBPARTY", version: "2")),
        ]

        // Act
        try await fixture.store(invites, in: room)
        try await fixture.store(invites, in: room)
        let transactions = fixture.probe.transactions

        // Assert
        #expect(transactions.count == 1)
        let records = (transactions.first ?? []).compactMap { change -> CallRecord? in
            guard case .updated(let record) = change else { return nil }
            return record
        }
        #expect(records.map(\.call.call.rawValue) == ["c-string", "c-number", "c-legacy", "c-future"])
        #expect(records.map(\.protocolLevel) == [.current, .current, .legacy, .current])
        #expect(records.map(\.caller.party?.rawValue) == ["BOBPARTY", "BOBPARTY", nil, "BOBPARTY"])
        #expect(records.allSatisfy { $0.direction == .incoming && $0.phase == .invited && $0.answer == .none })
        #expect(records.map(\.lifetime) == Array(repeating: .seconds(60), count: 4))
    }

    /// A hangup reached through pagination before its invite settles the record the moment the invite is
    /// stored, with the raw reason kept (V2, V11).
    @Test func hangupStoredBeforeItsInviteSettlesTheRecordOnArrival() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob
        let hangup = StoredEvent(
            id: TestIDs.event("h"), type: "m.call.hangup", sender: bob, timestamp: 2_000,
            content: CallContent.hangup("c1", party: "BOBPARTY", reason: "org.example.custom"))
        let invite = StoredEvent(
            id: TestIDs.event("i"), type: "m.call.invite", sender: bob, timestamp: 1_000,
            content: CallContent.invite("c1", party: "BOBPARTY"))

        // Act
        try await fixture.store([hangup], in: room)
        let before = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))
        try await fixture.store([invite], in: room)
        let after = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(before.knownValue == nil)
        #expect(after.knownValue?.phase == .hungUp(.unknown("org.example.custom")))
        #expect(fixture.probe.transactions.count == 1)
    }

    /// The caller leaving the room settles an open incoming call as `otherPartyLeft` in the membership
    /// transaction (spec "Behaviour on Room Leave", V3).
    @Test func callerLeavingSettlesTheOpenCall() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob
        try await fixture.setMembership(bob, .join, in: room)
        try await fixture.store(
            [StoredEvent(id: TestIDs.event("i"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("c1", party: "BOBPARTY"))],
            in: room)

        // Act
        try await fixture.setMembership(bob, .leave, in: room)
        let record = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(record.knownValue?.phase == .otherPartyLeft)
        #expect(fixture.probe.transactions.count == 2)
    }

    /// In a group room the caller selecting another user's answer settles the call for this account as
    /// `otherAnswerSelected`, and a hangup by a member who is not a party changes nothing.
    @Test func selectionOfAnotherUsersAnswerSettlesTheCallForThisAccount() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob
        let carol = CallStoreFixture.carol
        let dave = TestIDs.user("@dave:fabric.test")
        let events = [
            StoredEvent(id: TestIDs.event("i"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("c1", party: "BOBPARTY")),
            StoredEvent(id: TestIDs.event("a"), type: "m.call.answer", sender: carol, timestamp: 1_100, content: CallContent.answer("c1", party: "CAROLPTY")),
            StoredEvent(id: TestIDs.event("s"), type: "m.call.select_answer", sender: bob, timestamp: 1_200, content: CallContent.selectAnswer("c1", party: "BOBPARTY", selected: "CAROLPTY")),
            StoredEvent(id: TestIDs.event("h"), type: "m.call.hangup", sender: dave, timestamp: 1_300, content: CallContent.hangup("c1", party: "DAVEPRTY")),
        ]

        // Act
        try await fixture.store(events, in: room)
        let record = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(record.knownValue?.phase == .otherAnswerSelected)
        #expect(record.knownValue?.answer == .answered(.otherUser, party: TestIDs.party("CAROLPTY")))
    }

    /// A redacted invite no longer forms a record, and the reader reports the removal so a ring for it stops.
    @Test func redactedInviteRemovesTheRecord() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let invite = StoredEvent(
            id: TestIDs.event("i"), type: "m.call.invite", sender: CallStoreFixture.bob, timestamp: 1_000,
            content: CallContent.invite("c1", party: "BOBPARTY"))
        try await fixture.store([invite], in: room)

        // Act
        try await fixture.redact(invite, by: TestIDs.event("r"), in: room)
        let record = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(record.knownValue == nil)
        #expect(fixture.probe.transactions.last == [.removed(room: room, invite: invite.id)])
    }

    /// An answered call counts as active for 4 hours of server age without a hangup, and no longer after, so a
    /// vanished peer cannot silence rings forever.
    @Test func activeCallIgnoresAnAnsweredCallOlderThanFourHours() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let start: Int64 = 1_700_000_000_000
        try await fixture.store(
            [
                StoredEvent(id: TestIDs.event("i"), type: "m.call.invite", sender: CallStoreFixture.bob, timestamp: start, content: CallContent.invite("c1", party: "BOBPARTY")),
                StoredEvent(id: TestIDs.event("a"), type: "m.call.answer", sender: CallStoreFixture.alice, timestamp: start + 1_000, content: CallContent.answer("c1", party: "ALICEPTY")),
            ], in: room)

        // Act
        let soon = try await fixture.activeCall(at: ServerInstant(milliseconds: start + 3_600_000))
        let later = try await fixture.activeCall(at: ServerInstant(milliseconds: start + 5 * 3_600_000))

        // Assert
        #expect(soon == .active(CallKey(room: room, call: TestIDs.call("c1"))))
        #expect(later == ActiveCallState.none)
    }

    /// The invite's reported age is recorded; an invite without one reads `.unknown(.notReportedByServer)`,
    /// never zero.
    @Test func ageAtReceiptIsRecordedAndNeverZeroByDefault() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob

        // Act
        try await fixture.store(
            [
                StoredEvent(id: TestIDs.event("aged"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("aged", party: "BOBPARTY"), age: 4_500),
                StoredEvent(id: TestIDs.event("bare"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("bare", party: "BOBPARTY")),
            ], in: room)
        let aged = try await fixture.record(CallKey(room: room, call: TestIDs.call("aged")))
        let bare = try await fixture.record(CallKey(room: room, call: TestIDs.call("bare")))

        // Assert
        #expect(aged.knownValue?.ageAtReceipt.knownValue?.duration == .milliseconds(4_500))
        #expect(bare.knownValue?.ageAtReceipt.unknownReason == .notReportedByServer)
    }

    /// After a sequence of calls, answers, rejections, a departure and a redaction, the stored rows equal a
    /// rebuild from primary data (BB-A9).
    @Test func incrementalRowsEqualARebuild() async throws {
        // Arrange
        let fixture = try await CallStoreFixture.make()
        let bob = CallStoreFixture.bob
        let alice = CallStoreFixture.alice
        let rejected = StoredEvent(id: TestIDs.event("i2"), type: "m.call.invite", sender: alice, timestamp: 2_000, content: CallContent.invite("c2", party: "ALICEPTY", invitee: bob))
        try await fixture.setMembership(bob, .join, in: room)

        // Act
        try await fixture.store(
            [
                StoredEvent(id: TestIDs.event("i1"), type: "m.call.invite", sender: bob, timestamp: 1_000, content: CallContent.invite("c1", party: "BOBPARTY")),
                StoredEvent(id: TestIDs.event("a1"), type: "m.call.answer", sender: alice, timestamp: 1_100, content: CallContent.answer("c1", party: "ALICEPTY")),
                rejected,
                StoredEvent(id: TestIDs.event("r2"), type: "m.call.reject", sender: bob, timestamp: 2_100, content: CallContent.reject("c2", party: "BOBPARTY")),
                StoredEvent(id: TestIDs.event("i3"), type: "m.call.invite", sender: bob, timestamp: 3_000, content: CallContent.invite("c3", party: nil, version: 0)),
            ], in: room)
        try await fixture.setMembership(bob, .leave, in: room)
        try await fixture.redact(rejected, by: TestIDs.event("x"), in: room)
        let report = try await fixture.audit([room])
        let first = try await fixture.record(CallKey(room: room, call: TestIDs.call("c1")))

        // Assert
        #expect(report.mismatches.isEmpty)
        #expect(report.scopesAudited >= 1)
        #expect(first.knownValue?.phase == .otherPartyLeft)
    }
}

extension Knowledge {
    /// The value when known.
    var knownValue: Value? {
        switch self {
        case .known(let value): value
        case .confirmedAbsent, .unknown, .unavailable: nil
        }
    }

    /// The reason when unknown.
    var unknownReason: UnknownReason? {
        switch self {
        case .unknown(let reason): reason
        case .known, .confirmedAbsent, .unavailable: nil
        }
    }
}
