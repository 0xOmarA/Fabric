import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The room state model of DC 6.6 and 9.4 (PLAN W2.6 acceptance): only snapshots replace, deltas never
/// delete, invalid content reads as absent, encryption never leaves `encrypted`, and an own leave without an
/// event is verified before the room is removed.
///
/// Weaker oracle: these tests check the store against the rules of the spec and DC written into each test;
/// `RoomStateInteropTests` checks the same state map against tuwunel's `GET /state` (DC 20.2).
@Suite(.scratchDirectory)
struct RoomStateModelTests {
    /// With `state_after`, the timeline's state events never touch the state map; a complete snapshot
    /// replaces the non-member keys it did not carry and leaves member keys alone (DC 6.6, D3, C85).
    @Test func onlySnapshotsReplaceState() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let delta = try RoomEvents.join(
            RoomEvents.after([
                try RoomEvents.state("m.room.topic", "", #"{"topic":"Second"}"#, id: "$topic2"),
                try RoomEvents.state("m.room.member", "@bob:example.org", #"{"membership":"join"}"#, id: "$bob"),
            ]),
            timeline: [try RoomEvents.state("m.room.name", "", #"{"name":"From the timeline"}"#, id: "$name2"), try RoomEvents.message(id: "$m1")])
        let snapshot = try RoomEvents.join(
            RoomEvents.fullSnapshot(
                try RoomEvents.baseRoom().filter { !["$custom", "$name"].contains($0.eventIdText) }
                    + [try RoomEvents.state("m.room.name", "", #"{"name":"Third"}"#, id: "$name3")]))

        // Act
        try await harness.apply(delta)
        let afterDelta = try await harness.stateRows(RoomEvents.room)
        try await harness.apply(snapshot)
        let afterSnapshot = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(
            afterDelta == [
                "m.room.create| -> $create valid snapshot", "m.room.history_visibility| -> $visibility valid snapshot",
                "m.room.join_rules| -> $rules valid snapshot", "m.room.member|@alice:example.org -> $alice valid snapshot",
                "m.room.member|@bob:example.org -> $bob valid streamDelta", "m.room.member|@me:example.org -> $me valid snapshot",
                "m.room.name| -> $name valid snapshot", "m.room.power_levels| -> $power valid snapshot",
                "m.room.topic| -> $topic2 valid streamDelta", "org.example.custom|k -> $custom valid snapshot",
            ])
        #expect(
            afterSnapshot == [
                "m.room.create| -> $create valid snapshot", "m.room.history_visibility| -> $visibility valid snapshot",
                "m.room.join_rules| -> $rules valid snapshot", "m.room.member|@alice:example.org -> $alice valid snapshot",
                "m.room.member|@bob:example.org -> $bob valid streamDelta", "m.room.member|@me:example.org -> $me valid snapshot",
                "m.room.name| -> $name3 valid snapshot", "m.room.power_levels| -> $power valid snapshot",
                "m.room.topic| -> $topic valid snapshot",
            ])
    }

    /// Without `state_after`, the legacy `state` block is applied first and the timeline's state events are
    /// replayed after it in timeline order (DC 6.6, D3).
    @Test func legacyStateIsAppliedThenTheTimelineReplayed() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let delta = try RoomEvents.join(
            RoomEvents.legacy([try RoomEvents.state("m.room.topic", "", #"{"topic":"Before the timeline"}"#, id: "$topic2")]),
            timeline: [
                try RoomEvents.state("m.room.name", "", #"{"name":"Renamed"}"#, id: "$name2"), try RoomEvents.message(id: "$m1"),
                try RoomEvents.state("m.room.topic", "", #"{"topic":"In the timeline"}"#, id: "$topic3"),
            ])

        // Act
        try await harness.apply(delta)
        let rows = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(rows.contains("m.room.topic| -> $topic3 valid legacyReplay"))
        #expect(rows.contains("m.room.name| -> $name2 valid legacyReplay"))
        #expect(rows.count == 9)
    }

    /// Keys missing from a delta keep their values: empty deltas, a delta of one key and a legacy delta whose
    /// timeline holds only messages delete nothing (DC 6.6, C49).
    @Test func deltasNeverDelete() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let before = try await harness.stateRows(RoomEvents.room)
        let deltas = [
            try RoomEvents.join(RoomEvents.after([])),
            try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.topic", "", #"{"topic":"Second"}"#, id: "$topic2")])),
            try RoomEvents.join(RoomEvents.legacy([]), timeline: [try RoomEvents.message(id: "$m1"), try RoomEvents.message(id: "$m2")]),
        ]

        // Act
        for delta in deltas {
            try await harness.apply(delta)
        }
        let after = try await harness.stateRows(RoomEvents.room)

        // Assert
        #expect(before.count == 9)
        #expect(after == before.map { $0 == "m.room.topic| -> $topic valid snapshot" ? "m.room.topic| -> $topic2 valid streamDelta" : $0 })
    }

    /// Invalid content takes its key, so the map keeps the server's keys, and reads exactly like a missing key:
    /// the history visibility falls back to its default, the topic reads as confirmed absent and an invalid
    /// member event removes the member from the member list (backbone 8.2, DC 6.6, C47).
    @Test func invalidStateContentReadsAsAbsent() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let bob = try UserId("@bob:example.org")
        try await harness.apply(
            try RoomEvents.join(
                RoomEvents.fullSnapshot(
                    try RoomEvents.baseRoom() + [try RoomEvents.state("m.room.member", bob.rawValue, #"{"membership":"join"}"#, id: "$bob")])))
        let delta = try RoomEvents.join(
            RoomEvents.after([
                try RoomEvents.state("m.room.topic", "", #"{"topic":42}"#, id: "$badTopic"),
                try RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":5}"#, id: "$badVisibility"),
                try RoomEvents.state("m.room.member", bob.rawValue, #"{"displayname":"Bob"}"#, id: "$badBob"),
            ]))
        let facts = harness.facts

        // Act
        try await harness.apply(delta)
        let rows = try await harness.stateRows(RoomEvents.room)
        let read = try await harness.read { txn throws(StoreFailure) in
            ReadBack(
                visibility: try facts.historyVisibility(of: RoomEvents.room, in: txn),
                topic: try facts.state("m.room.topic", of: RoomEvents.room, in: txn).isConfirmedAbsent,
                members: try facts.members(of: RoomEvents.room, in: txn).members.map(\.user.rawValue))
        }

        // Assert
        #expect(rows.contains("m.room.topic| -> $badTopic invalidTreatedAbsent streamDelta"))
        #expect(rows.contains("m.room.history_visibility| -> $badVisibility invalidTreatedAbsent streamDelta"))
        #expect(rows.contains("m.room.member|@bob:example.org -> $badBob invalidTreatedAbsent streamDelta"))
        #expect(rows.count == 10)
        #expect(read.visibility == .confirmedAbsent)
        #expect(read.topic)
        #expect(read.members == ["@alice:example.org", "@me:example.org"])
    }

    /// Once encrypted, a room stays encrypted with the settings of its first event: a complete snapshot
    /// without the event, invalid content, an event with another algorithm in the timeline and the state
    /// endpoint's 404 only record the downgrade (DC 9.4, C62, C86).
    @Test func encryptionNeverLeavesEncrypted() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        let room = RoomEvents.room
        let plain = try RoomEvents.baseRoom()
        let ingest = harness.ingest
        let facts = harness.facts
        let issued = try CommitSeq(0)
        let firstEvent = try EventId("$enc1")
        let steps: [EncryptionStep] = [
            .delta(try RoomEvents.join(RoomEvents.fullSnapshot(plain))),
            .delta(try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_msgs":50}"#, id: "$enc1")]))),
            .delta(try RoomEvents.join(RoomEvents.fullSnapshot(plain))),
            .delta(try RoomEvents.join(RoomEvents.after([try RoomEvents.state("m.room.encryption", "", #"{"algorithm":7}"#, id: "$enc2")]))),
            .delta(try RoomEvents.join(RoomEvents.after([]), timeline: [try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"org.example.other"}"#, id: "$enc3")])),
            .notFound,
        ]

        // Act
        var trail: [RoomEncryption] = []
        for step in steps {
            switch step {
            case .delta(let delta):
                try await harness.apply(delta)
            case .notFound:
                _ = try await harness.write { txn throws(StoreFailure) in
                    try ingest.applyEncryptionStateAnswer(.notFound, room: room, issuedAt: issued, in: &txn)
                }
            }
            trail.append(try await harness.read { txn throws(StoreFailure) in try facts.encryption(of: room, in: txn) })
        }
        let first = try await harness.read { txn throws(StoreFailure) in try txn.lookup(firstEvent) }

        // Assert
        guard case .interned(let reference) = first, case .unencrypted(let confirmation) = trail[0] else {
            Issue.record("expected the first event interned and the room confirmed unencrypted, got \(trail)")
            return
        }
        let settings = EncryptionSettings(
            algorithm: .megolmV1, rotation: MegolmRotation(period: .specDefault, messages: .declared(50)), event: reference.nid)
        #expect(confirmation.evidence == .fullStateSnapshot)
        #expect(trail[1] == .encrypted(settings, downgrade: .none))
        #expect(trail[2...] == [RoomEncryption](repeating: .encrypted(settings, downgrade: .encryptionStateMissingOrInvalid), count: 4)[...])
    }

    /// A `leave` section without the user's own leave event changes nothing and asks for verification; only
    /// the verified member event removes the room, with its live end sealed (DC 9.1, C49).
    @Test func ownLeaveWithoutEventVerifiedBeforeRemoval() async throws {
        // Arrange
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        let joined = try await harness.meta(RoomEvents.room)
        let leave = try RoomEvents.delta(.leave, RoomEvents.after([]))

        // Act
        let unverified = try await harness.apply(leave)
        let afterSection = try await harness.meta(RoomEvents.room)
        let verified = try await harness.applyOwnMembership(.left, room: RoomEvents.room)
        let afterVerification = try await harness.meta(RoomEvents.room)

        // Assert
        #expect(unverified.membership == .mismatch(OwnMembershipMismatch(stored: .joined, section: .leave)))
        #expect(afterSection == joined)
        #expect(verified == .transition(OwnMembershipTransition(from: .stored(.joined), to: .left)))
        guard case .known(let before) = joined, case .known(let after) = afterVerification else {
            Issue.record("expected the room's metadata, got \(joined) and \(afterVerification)")
            return
        }
        #expect(before.ownMembership == .joined)
        #expect(after.ownMembership == .left)
        #expect(after.live == .sealed)
        #expect(after.membershipEpoch == before.membershipEpoch)
    }
}

/// One step of the encryption sequence.
private enum EncryptionStep {
    /// A synced delta.
    case delta(RoomDelta)
    /// The state endpoint answered 404.
    case notFound
}

/// Facts read back after an invalid delta.
private struct ReadBack: Sendable {
    /// The history visibility.
    let visibility: Knowledge<HistoryVisibility>
    /// Whether the topic reads as confirmed absent.
    let topic: Bool
    /// The member list's user IDs.
    let members: [String]
}

extension StateKeyReading {
    /// Whether the reading is a confirmed absence.
    var isConfirmedAbsent: Bool {
        if case .absent(.confirmed) = self {
            return true
        }
        return false
    }
}
